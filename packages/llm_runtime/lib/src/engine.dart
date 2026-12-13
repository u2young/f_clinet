import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'bindings.dart';

/// 引擎加载参数。
class LlmParams {
  const LlmParams({this.nCtx = 2048, this.nThreads = 0, this.nBatch = 512});

  /// 上下文长度（token）。
  final int nCtx;

  /// 线程数；0 表示由 native 侧取默认值。
  final int nThreads;

  /// 批大小。
  final int nBatch;
}

/// 本地推理引擎句柄。
///
/// 生命周期：`load` 一次 → `generate` 多次 → `dispose` 一次。
/// 生成是同步阻塞的，**必须**在独立 isolate 中调用（见 `LlmWorker`）；
/// 主 isolate 只持有地址用于 `cancel`。
class LlmEngine {
  LlmEngine._(this._native, this._handle);

  static const int _errorCap = 512;

  final LlmNative _native;
  Pointer<LlmEngineHandle>? _handle;

  /// 加载模型；模型文件缺失与加载失败返回不同错误码。
  static LlmEngine load(
    String modelPath, {
    LlmParams params = const LlmParams(),
    LlmNative? native,
  }) {
    if (!File(modelPath).existsSync()) {
      throw const LlmException(LlmErrorCode.modelMissing);
    }
    final LlmNative lib = native ?? LlmNative.open();
    final Pointer<Utf8> path = modelPath.toNativeUtf8();
    final Pointer<Uint8> err = calloc<Uint8>(_errorCap);
    try {
      final Pointer<LlmEngineHandle> handle =
          lib.load(path, params.nCtx, params.nThreads, params.nBatch, err, _errorCap);
      if (handle == nullptr) {
        throw LlmException(LlmErrorCode.modelLoad, _readError(err));
      }
      return LlmEngine._(lib, handle);
    } finally {
      calloc.free(path);
      calloc.free(err);
    }
  }

  /// 是否已加载且未释放。
  bool get isLoaded {
    final Pointer<LlmEngineHandle>? handle = _handle;
    return handle != null && _native.isLoaded(handle);
  }

  /// 引擎地址；主 isolate 用它调用 [LlmNative.cancelAddress]。
  int get address => _handle?.address ?? 0;

  /// 同步流式生成：每得到一个 token 片段调用一次 [onToken]。
  ///
  /// 取消通过 [cancel]（可在另一个 isolate 调用），native 会在下一个 token
  /// 前检查标记并返回 `LlmErrorCode.cancelled`。
  void generate({
    required String prompt,
    String? systemPrompt,
    int maxTokens = 128,
    double temperature = 0.7,
    double topP = 0.95,
    int topK = 40,
    int seed = 42,
    required void Function(String piece) onToken,
  }) {
    final Pointer<LlmEngineHandle>? handle = _handle;
    if (handle == null) {
      throw const LlmException(LlmErrorCode.invalidArgument, '引擎已释放');
    }
    final Pointer<Utf8> promptPtr = prompt.toNativeUtf8();
    final Pointer<Utf8> systemPtr = (systemPrompt ?? '').toNativeUtf8();
    final Pointer<Uint8> err = calloc<Uint8>(_errorCap);
    // token piece 可能把一个多字节 UTF-8 字符切成两半，先按字节缓存，
    // 只把完整字符交给 onToken，避免中文出现乱码。
    final List<int> pending = <int>[];
    final NativeCallable<LlmTokenCallbackNative> callback =
        NativeCallable<LlmTokenCallbackNative>.isolateLocal(
      (Pointer<Utf8> piece, int length, Pointer<Void> _) {
        pending.addAll(piece.cast<Uint8>().asTypedList(length));
        final int complete = _completeUtf8PrefixLength(pending);
        if (complete > 0) {
          final String text = utf8.decode(
            Uint8List.fromList(pending.sublist(0, complete)),
            allowMalformed: true,
          );
            pending.removeRange(0, complete);
            if (text.isNotEmpty) {
              onToken(text);
            }
        }
      },
    );
    try {
      final int code = _native.chat(
        handle,
        systemPtr,
        promptPtr,
        maxTokens,
        temperature,
        topP,
        topK,
        seed,
        callback.nativeFunction,
        nullptr,
        err,
        _errorCap,
      );
      if (pending.isNotEmpty) {
        final String tail = utf8.decode(
          Uint8List.fromList(pending),
          allowMalformed: true,
        );
        if (tail.isNotEmpty) {
          onToken(tail);
        }
        pending.clear();
      }
      if (code != LlmErrorCode.ok.code) {
        throw LlmException(LlmErrorCode.fromCode(code), _readError(err));
      }
    } finally {
      callback.close();
      calloc.free(promptPtr);
      calloc.free(systemPtr);
      calloc.free(err);
    }
  }

  /// 请求取消当前生成；线程安全，可以在主 isolate 调用。
  void cancel() {
    final Pointer<LlmEngineHandle>? handle = _handle;
    if (handle != null) {
      _native.cancel(handle);
    }
  }

  /// 释放模型与上下文；重复调用安全。
  void dispose() {
    final Pointer<LlmEngineHandle>? handle = _handle;
    if (handle == null) {
      return;
    }
    _handle = null;
    _native.free(handle);
  }

  static String _readError(Pointer<Uint8> err) {
    try {
      return err.cast<Utf8>().toDartString();
    } on Object {
      return '';
    }
  }
}

/// 返回 [bytes] 中"完整 UTF-8 字符"前缀的字节数；末尾不完整序列留给下一次。
int _completeUtf8PrefixLength(List<int> bytes) {
  int index = 0;
  while (index < bytes.length) {
    final int first = bytes[index];
    int length;
    if (first < 0x80) {
      length = 1;
    } else if ((first & 0xE0) == 0xC0) {
      length = 2;
    } else if ((first & 0xF0) == 0xE0) {
      length = 3;
    } else if ((first & 0xF8) == 0xF0) {
      length = 4;
    } else {
      // 非法首字节：按 1 字节交给 allowMalformed 处理。
      length = 1;
    }
    if (index + length > bytes.length) {
      break;
    }
    bool valid = true;
    for (int i = 1; i < length; i++) {
      if ((bytes[index + i] & 0xC0) != 0x80) {
        valid = false;
        break;
      }
    }
    index += valid ? length : 1;
  }
  return index;
}
