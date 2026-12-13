import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// 本地引擎错误码，与 `src/llm_shim.h` 的 `llm_error_code` 一一对应。
///
/// 只在本包内部使用；对外（P3 的 `LlmService`）会映射成契约层错误码，
/// 避免把 native 细节泄漏给 feature 模块。
enum LlmErrorCode {
  ok(0, 'ok'),
  modelMissing(1, '模型文件不存在'),
  modelLoad(2, '模型加载失败（文件缺失或 GGUF 损坏）'),
  context(3, '创建推理上下文失败'),
  tokenize(4, '提示词编码失败'),
  decode(5, '推理失败'),
  cancelled(6, '生成已取消'),
  busy(7, '引擎正忙'),
  invalidArgument(8, '参数非法'),
  promptTooLong(9, '提示词超出上下文长度'),
  unknown(100, '未知错误');

  const LlmErrorCode(this.code, this.message);

  /// native 错误码。
  final int code;

  /// 可读文案。
  final String message;

  static LlmErrorCode fromCode(int code) {
    for (final LlmErrorCode value in values) {
      if (value.code == code) {
        return value;
      }
    }
    return unknown;
  }
}

/// native 层错误，携带错误码与可选细节。
class LlmException implements Exception {
  const LlmException(this.code, [this.detail]);

  final LlmErrorCode code;
  final String? detail;

  @override
  String toString() =>
      detail == null || detail!.isEmpty ? code.message : '${code.message}：$detail';
}

final class LlmEngineHandle extends Opaque {}

typedef _LoadNative = Pointer<LlmEngineHandle> Function(
  Pointer<Utf8>,
  Int32,
  Int32,
  Int32,
  Pointer<Uint8>,
  Int32,
);
typedef _LoadDart = Pointer<LlmEngineHandle> Function(
  Pointer<Utf8>,
  int,
  int,
  int,
  Pointer<Uint8>,
  int,
);
typedef LlmTokenCallbackNative = Void Function(Pointer<Utf8>, Int32, Pointer<Void>);
typedef _ChatNative = Int32 Function(
  Pointer<LlmEngineHandle>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int32,
  Float,
  Float,
  Int32,
  Uint32,
  Pointer<NativeFunction<LlmTokenCallbackNative>>,
  Pointer<Void>,
  Pointer<Uint8>,
  Int32,
);
typedef _ChatDart = int Function(
  Pointer<LlmEngineHandle>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
  double,
  double,
  int,
  int,
  Pointer<NativeFunction<LlmTokenCallbackNative>>,
  Pointer<Void>,
  Pointer<Uint8>,
  int,
);
typedef _VoidFromEngineNative = Void Function(Pointer<LlmEngineHandle>);
typedef _VoidFromEngineDart = void Function(Pointer<LlmEngineHandle>);
typedef _IntFromEngineNative = Int32 Function(Pointer<LlmEngineHandle>);
typedef _IntFromEngineDart = int Function(Pointer<LlmEngineHandle>);
typedef _StringFromIntNative = Pointer<Utf8> Function(Int32);
typedef _StringFromIntDart = Pointer<Utf8> Function(int);

/// native 库封装：只做符号绑定与图层路径解析。
class LlmNative {
  LlmNative._(DynamicLibrary library)
      : _load = library.lookupFunction<_LoadNative, _LoadDart>('llm_load'),
        _chat = library.lookupFunction<_ChatNative, _ChatDart>('llm_chat'),
        _cancel = library.lookupFunction<_VoidFromEngineNative, _VoidFromEngineDart>('llm_cancel'),
        _free = library.lookupFunction<_VoidFromEngineNative, _VoidFromEngineDart>('llm_free'),
        _loaded = library.lookupFunction<_IntFromEngineNative, _IntFromEngineDart>('llm_loaded'),
        _errorString =
            library.lookupFunction<_StringFromIntNative, _StringFromIntDart>('llm_error_string');

  /// 打开动态库；默认按 [resolveLibraryPath] 的候选顺序查找。
  factory LlmNative.open([String? path]) =>
      LlmNative._(DynamicLibrary.open(path ?? resolveLibraryPath()));

  final _LoadDart _load;
  final _ChatDart _chat;
  final _VoidFromEngineDart _cancel;
  final _VoidFromEngineDart _free;
  final _IntFromEngineDart _loaded;
  final _StringFromIntDart _errorString;

  /// 加载模型；失败返回 nullptr，由调用方读取错误缓冲。
  Pointer<LlmEngineHandle> load(
    Pointer<Utf8> modelPath,
    int nCtx,
    int nThreads,
    int nBatch,
    Pointer<Uint8> errBuf,
    int errCap,
  ) =>
      _load(modelPath, nCtx, nThreads, nBatch, errBuf, errCap);

  /// 流式生成；返回 0 表示成功，其余见 [LlmErrorCode]。
  int chat(
    Pointer<LlmEngineHandle> engine,
    Pointer<Utf8> systemPrompt,
    Pointer<Utf8> userPrompt,
    int maxTokens,
    double temperature,
    double topP,
    int topK,
    int seed,
    Pointer<NativeFunction<LlmTokenCallbackNative>> callback,
    Pointer<Void> userData,
    Pointer<Uint8> errBuf,
    int errCap,
  ) =>
      _chat(
        engine,
        systemPrompt,
        userPrompt,
        maxTokens,
        temperature,
        topP,
        topK,
        seed,
        callback,
        userData,
        errBuf,
        errCap,
      );

  void cancel(Pointer<LlmEngineHandle> engine) => _cancel(engine);

  /// 跨 isolate 取消：worker isolate 把引擎地址发给主 isolate，主 isolate 据此调用。
  void cancelAddress(int address) => _cancel(Pointer<LlmEngineHandle>.fromAddress(address));

  void free(Pointer<LlmEngineHandle> engine) => _free(engine);

  bool isLoaded(Pointer<LlmEngineHandle> engine) => _loaded(engine) == 1;

  String errorString(int code) => _errorString(code).toDartString();

  /// 动态库文件名（当前只有 Windows，其他平台在 P8/P9 补）。
  static String libraryFileName() {
    if (Platform.isWindows) {
      return 'llm_runtime.dll';
    }
    if (Platform.isMacOS) {
      return 'llm_runtime.dylib';
    }
    return 'llm_runtime.so';
  }

  /// 动态库解析顺序：
  /// 1. 环境变量 `LLM_RUNTIME_LIBRARY`（CI / 调试可覆盖）；
  /// 2. 可执行文件旁（`flutter run` / 安装包）；
  /// 3. 从当前目录向上找仓库内预编译产物（单测）。
  static String resolveLibraryPath() {
    final String? override = Platform.environment['LLM_RUNTIME_LIBRARY'];
    if (override != null && override.isNotEmpty) {
      return override;
    }
    for (final String candidate in _candidates()) {
      if (File(candidate).existsSync()) {
        return candidate;
      }
    }
    // 交给系统搜索路径；失败时 DynamicLibrary.open 会抛出可读异常。
    return libraryFileName();
  }

  static Iterable<String> _candidates() sync* {
    final String name = libraryFileName();
    if (Platform.resolvedExecutable.isNotEmpty) {
      yield p.join(p.dirname(Platform.resolvedExecutable), name);
    }
    Directory dir = Directory.current.absolute;
    for (int i = 0; i < 8; i++) {
      yield p.join(
        dir.path,
        'packages',
        'llm_runtime',
        'third_party',
        'llm_engine',
        Platform.isWindows ? 'windows/x64' : '${Platform.operatingSystem}/x64',
        name,
      );
      yield p.join(dir.path, name);
      final Directory parent = dir.parent;
      if (parent.path == dir.path) {
        break;
      }
      dir = parent;
    }
  }
}
