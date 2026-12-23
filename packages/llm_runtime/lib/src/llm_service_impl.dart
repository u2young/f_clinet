import 'dart:async';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:path/path.dart' as p;

import 'bindings.dart';
import 'engine.dart';
import 'isolate_worker.dart';
import 'model_manifest.dart';

/// 把 `LlmWorker` 适配成契约层的 [LlmService]。
///
/// 职责：模型校验、按需加载、事件化流式输出、指标统计、取消与释放。
/// 参数由调用方每次传入，因此设置页改动后下一轮自动生效；nCtx/nThreads
/// 变化会触发引擎重载。
class LlmServiceAdapter implements LlmService {
  LlmServiceAdapter({
    String? modelsDir,
    String? modelId,
    DiagnosticsSink? diagnostics,
  })  : _modelsDir = modelsDir ?? defaultModelsDir(),
        _modelId = modelId,
        _diagnostics = diagnostics;

  final String _modelsDir;

  /// 诊断出口；监控模块被删除时为 null（所有打点自动退化为空操作）。
  final DiagnosticsSink? _diagnostics;

  /// 为空时使用 manifest 的 default；评测/调试可显式指定。
  final String? _modelId;

  final StreamController<LlmStatus> _statusController =
      StreamController<LlmStatus>.broadcast();
  final List<LlmStatus> _statusHistory = <LlmStatus>[];

  LlmStatus _status = const LlmStatus(LlmStatusKind.idle);
  Future<void>? _initializing;
  LlmWorker? _worker;
  LlmParameters? _loadedParameters;
  String? _modelPath;
  String? _modelName;
  double? _pendingLoadMs;
  bool _generating = false;
  bool _cancelRequested = false;
  bool _disposed = false;

  /// 默认模型目录：环境变量（测试/开发）> 安装包随包的 `<exe>\models` > 应用数据目录。
  static String defaultModelsDir() {
    final String? override = Platform.environment['F_CLINET_MODELS_DIR'];
    if (override != null && override.trim().isNotEmpty) {
      return override;
    }
    // 安装版：模型由安装包落在应用目录的 models 下，用户无需额外准备。
    final String packaged =
        p.join(p.dirname(Platform.resolvedExecutable), 'models');
    if (File(p.join(packaged, 'manifest.json')).existsSync()) {
      return packaged;
    }
    final Map<String, String> env = Platform.environment;
    if (Platform.isWindows) {
      final String? localAppData = env['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        return p.join(localAppData, 'f_clinet', 'models');
      }
    } else if (Platform.isMacOS) {
      final String? home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        return p.join(home, 'Library', 'Application Support', 'f_clinet', 'models');
      }
    } else {
      final String? xdg = env['XDG_DATA_HOME'];
      if (xdg != null && xdg.isNotEmpty) {
        return p.join(xdg, 'f_clinet', 'models');
      }
      final String? home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        return p.join(home, '.local', 'share', 'f_clinet', 'models');
      }
    }
    return p.join(Directory.systemTemp.path, 'f_clinet', 'models');
  }

  /// 模型目录（只读，便于日志与设置页展示）。
  String get modelsDir => _modelsDir;

  @override
  LlmStatus get status => _status;

  @override
  Stream<LlmStatus> get statusChanges => Stream<LlmStatus>.multi(
        (MultiStreamController<LlmStatus> controller) {
          controller.add(_status);
          final StreamSubscription<LlmStatus> subscription =
              _statusController.stream.listen(controller.add);
          controller.onCancel = subscription.cancel;
        },
      );

  @override
  Future<void> initialize() {
    final Future<void>? running = _initializing;
    if (running != null) {
      return running;
    }
    final Future<void> future = _validateModel();
    _initializing = future;
    return future.whenComplete(() => _initializing = null);
  }

  Future<void> _validateModel() async {
    if (_disposed) {
      return;
    }
    // 校验 400MB 级模型要读整文件，成功一次后不再重复，避免每轮都产生秒级延迟。
    if (_status.isReady && _modelPath != null) {
      return;
    }
    _setStatus(const LlmStatus(LlmStatusKind.validating, message: '正在校验模型文件'));
    try {
      final ModelManifest manifest = await ModelManifest.load(_modelsDir);
      final ModelManifestEntry entry = _modelId == null
          ? manifest.defaultModel
          : manifest.modelById(_modelId);
      _modelPath = await ModelManifest.verifyModel(_modelsDir, entry);
      _modelName = entry.id;
      _diagnostics?.mark('model_ready', attrs: <String, Object?>{
        'model_id': entry.id,
        'quantization': entry.quantization,
        'license': entry.license,
      });
      _setStatus(LlmStatus(LlmStatusKind.ready, modelName: entry.id, message: '模型校验通过'));
    } on AppException catch (error) {
      _diagnostics?.error(error, StackTrace.current, code: error.error.code);
      _setStatus(_statusForError(error.error, error.detail));
    } on Object catch (error) {
      _diagnostics?.error(error, StackTrace.current);
      _setStatus(LlmStatus(LlmStatusKind.error, message: '$error'));
    }
  }

  @override
  Stream<LlmStreamEvent> generate({
    required String prompt,
    String? systemPrompt,
    LlmParameters parameters = const LlmParameters(),
  }) {
    final StreamController<LlmStreamEvent> controller =
        StreamController<LlmStreamEvent>();
    if (_generating) {
      controller.add(const LlmErrorEvent(
        AppError.generationFailed,
        detail: '上一轮生成尚未结束',
      ));
      controller.close();
      return controller.stream;
    }
    _generating = true;
    _cancelRequested = false;
    unawaited(_runGeneration(
      controller: controller,
      prompt: prompt,
      systemPrompt: systemPrompt,
      parameters: parameters,
    ));
    return controller.stream;
  }

  Future<void> _runGeneration({
    required StreamController<LlmStreamEvent> controller,
    required String prompt,
    required String? systemPrompt,
    required LlmParameters parameters,
  }) async {
    final Stopwatch stopwatch = Stopwatch()..start();
    int? firstTokenMs;
    int tokenCount = 0;
    controller.onCancel = () {
      _cancelRequested = true;
      _worker?.cancel();
    };
    try {
      await initialize();
      final String? modelPath = _modelPath;
      if (!_status.isReady || modelPath == null) {
        controller.add(LlmErrorEvent(
          _status.kind == LlmStatusKind.checksumMismatch
              ? AppError.modelCorrupted
              : AppError.modelMissing,
          detail: _status.message,
        ));
        return;
      }
      final LlmWorker worker = await _ensureWorker(modelPath, parameters);
      final double? loadMs = _pendingLoadMs;
      _pendingLoadMs = null;
      await for (final String token in worker.generate(
        prompt: prompt,
        systemPrompt: systemPrompt,
        maxTokens: parameters.maxTokens,
        temperature: parameters.temperature,
        topP: parameters.topP,
        topK: parameters.topK,
      )) {
        firstTokenMs ??= stopwatch.elapsedMilliseconds;
        tokenCount++;
        if (!controller.isClosed) {
          controller.add(LlmTokenEvent(token));
        }
      }
      if (!controller.isClosed) {
        if (_cancelRequested) {
          controller.add(const LlmErrorEvent(AppError.generationCancelled));
        } else {
          final LlmMetrics metrics = LlmMetrics(
            firstTokenMs: firstTokenMs,
            totalMs: stopwatch.elapsedMilliseconds,
            tokenCount: tokenCount,
          );
          controller.add(LlmDoneEvent(metrics));
          _diagnostics?.mark('inference', attrs: <String, Object?>{
            'model_id': _modelName ?? _status.modelName ?? '',
            'first_token_ms': metrics.firstTokenMs,
            'tokens_per_second': metrics.tokensPerSecond,
            'token_count': metrics.tokenCount,
            'load_ms': loadMs,
          });
        }
      }
    } on AppException catch (error) {
      _diagnostics?.error(error, StackTrace.current, code: error.error.code);
      if (!controller.isClosed) {
        controller.add(LlmErrorEvent(error.error, detail: error.detail));
      }
    } on LlmException catch (error) {
      _diagnostics?.error(error, StackTrace.current, code: error.code.name);
      if (!controller.isClosed) {
        controller.add(_eventForError(error));
      }
    } on Object catch (error) {
      _diagnostics?.error(error, StackTrace.current);
      if (!controller.isClosed) {
        controller.add(LlmErrorEvent(AppError.generationFailed, detail: '$error'));
      }
    } finally {
      _generating = false;
      _cancelRequested = false;
      if (!controller.isClosed) {
        await controller.close();
      }
    }
  }

  Future<LlmWorker> _ensureWorker(
    String modelPath,
    LlmParameters parameters,
  ) async {
    final LlmParameters? loaded = _loadedParameters;
    final bool sameContext = loaded != null &&
        loaded.nCtx == parameters.nCtx &&
        loaded.nThreads == parameters.nThreads;
    final LlmWorker? existing = _worker;
    if (existing != null && sameContext) {
      return existing;
    }
    if (existing != null) {
      await existing.dispose();
      _worker = null;
      _loadedParameters = null;
    }
    _setStatus(const LlmStatus(LlmStatusKind.loading, message: '正在加载模型'));
    final Stopwatch loadWatch = Stopwatch()..start();
    final LlmWorker worker = await LlmWorker.start(
      modelPath: modelPath,
      params: LlmParams(
        nCtx: parameters.nCtx,
        nThreads: parameters.nThreads,
        nBatch: parameters.nCtx < 512 ? parameters.nCtx : 512,
      ),
    );
    loadWatch.stop();
    _pendingLoadMs = loadWatch.elapsedMilliseconds.toDouble();
    _diagnostics?.mark('model_load', attrs: <String, Object?>{
      'load_ms': _pendingLoadMs,
      'n_ctx': parameters.nCtx,
      'n_threads': parameters.nThreads,
    });
    _worker = worker;
    _loadedParameters = parameters;
    _setStatus(LlmStatus(
      LlmStatusKind.ready,
      modelName: _modelName,
      message: '引擎已就绪',
    ));
    return worker;
  }

  @override
  Future<void> cancel() async {
    _cancelRequested = true;
    _worker?.cancel();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await _worker?.dispose();
    _worker = null;
    _loadedParameters = null;
    await _statusController.close();
  }

  LlmErrorEvent _eventForError(Object error) {
    if (error is LlmException) {
      switch (error.code) {
        case LlmErrorCode.modelMissing:
          return LlmErrorEvent(AppError.modelMissing, detail: error.detail);
        case LlmErrorCode.modelLoad:
        case LlmErrorCode.context:
          return LlmErrorEvent(AppError.engineInitFailed, detail: error.detail);
        case LlmErrorCode.busy:
          return const LlmErrorEvent(AppError.generationFailed, detail: '引擎正忙');
        case LlmErrorCode.cancelled:
          return const LlmErrorEvent(AppError.generationCancelled);
        case LlmErrorCode.invalidArgument:
          return LlmErrorEvent(AppError.generationFailed, detail: error.detail);
        case LlmErrorCode.promptTooLong:
          return const LlmErrorEvent(AppError.generationFailed, detail: '提示词过长');
        case LlmErrorCode.ok:
        case LlmErrorCode.tokenize:
        case LlmErrorCode.decode:
        case LlmErrorCode.unknown:
          return LlmErrorEvent(AppError.generationFailed, detail: error.detail);
      }
    }
    return LlmErrorEvent(AppError.generationFailed, detail: '$error');
  }

  LlmStatus _statusForError(AppError error, String? detail) {
    switch (error) {
      case AppError.modelMissing:
        return LlmStatus(LlmStatusKind.modelMissing, message: detail ?? error.message);
      case AppError.modelCorrupted:
        return LlmStatus(
          LlmStatusKind.checksumMismatch,
          message: detail ?? error.message,
        );
      case AppError.configMissing:
      case AppError.configInvalid:
        return LlmStatus(LlmStatusKind.modelMissing, message: detail ?? error.message);
      case AppError.ioFailure:
        return LlmStatus(LlmStatusKind.error, message: detail ?? error.message);
      default:
        return LlmStatus(LlmStatusKind.error, message: detail ?? error.message);
    }
  }

  void _setStatus(LlmStatus status) {
    _status = status;
    _statusHistory.add(status);
    if (!_statusController.isClosed) {
      _statusController.add(status);
    }
  }

  /// 状态历史（便于测试与排障）。
  List<LlmStatus> get statusHistory => List<LlmStatus>.unmodifiable(_statusHistory);
}
