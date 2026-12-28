import 'dart:async';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'bindings.dart';
import 'engine.dart';
import 'isolate_worker.dart';
import 'model_manifest.dart';

/// 把 `LlmWorker` 适配成契约层的 [LlmService]，同时实现 [ModelCatalog]。
///
/// 职责：模型清单读写、文件校验、发现/导入/卸载、切换与回滚、
/// 按需加载、事件化流式输出、指标统计、取消与释放。
class LlmServiceAdapter implements LlmService, ModelCatalog {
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

  /// 为空时使用 manifest 的 default；切换后指向新模型。
  String? _modelId;

  final StreamController<LlmStatus> _statusController =
      StreamController<LlmStatus>.broadcast();
  final StreamController<ModelSwitchState> _switchController =
      StreamController<ModelSwitchState>.broadcast();
  final StreamController<List<ModelInfo>> _modelsController =
      StreamController<List<ModelInfo>>.broadcast();
  final List<LlmStatus> _statusHistory = <LlmStatus>[];
  final List<ModelInfo> _models = <ModelInfo>[];
  final Set<String> _verifiedIds = <String>{};

  LlmStatus _status = const LlmStatus(LlmStatusKind.idle);
  ModelSwitchState _switchState = const ModelSwitchState();
  ModelManifest? _manifest;
  Future<void>? _initializing;
  LlmWorker? _worker;
  LlmParameters? _loadedParameters;
  String? _modelPath;
  String? _modelName;
  String? _currentId;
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

  // ---------------------------------------------------------------------------
  // ModelCatalog
  // ---------------------------------------------------------------------------

  @override
  List<ModelInfo> get models => List<ModelInfo>.unmodifiable(_models);

  @override
  ModelInfo? get current {
    final String? id = _currentId;
    if (id == null) {
      return null;
    }
    for (final ModelInfo info in _models) {
      if (info.id == id) {
        return info;
      }
    }
    return null;
  }

  @override
  ModelSwitchState get switchState => _switchState;

  @override
  Stream<ModelSwitchState> get switchChanges => _switchController.stream;

  @override
  Stream<List<ModelInfo>> get modelsChanges => _modelsController.stream;

  @override
  Future<void> refresh({bool verify = false}) async {
    final ModelManifest manifest = await _loadManifest();
    if (verify) {
      for (final ModelManifestEntry entry in manifest.models) {
        try {
          await _verifyEntry(entry, force: true);
        } on AppException {
          _verifiedIds.remove(entry.id);
        }
      }
    }
    await _rebuildModels();
  }

  @override
  Future<ModelInfo> importModel(
    String sourcePath, {
    String? displayName,
    ModelTier tier = ModelTier.standard,
  }) async {
    _ensureIdle('导入模型');
    final File source = File(sourcePath);
    if (!sourcePath.toLowerCase().endsWith('.gguf')) {
      throw const AppException(AppError.configInvalid, '只支持导入 .gguf 文件');
    }
    if (!await source.exists()) {
      throw AppException(AppError.modelMissing, '源文件不存在：$sourcePath');
    }
    final int size = await source.length();
    if (size <= 0) {
      throw const AppException(AppError.configInvalid, '源文件为空');
    }
    final String hash = await _sha256OfFile(source);
    final ModelManifest manifest = await _loadManifestOrDefault();

    for (final ModelManifestEntry entry in manifest.models) {
      if (entry.sha256 == hash) {
        throw AppException(
          AppError.configInvalid,
          '相同模型已存在：${entry.id}',
        );
      }
    }

    final String baseId = _sanitizeId(p.basenameWithoutExtension(sourcePath));
    String id = baseId;
    int suffix = 2;
    final Directory dir = Directory(_modelsDir);
    await dir.create(recursive: true);
    while (manifest.models.any((ModelManifestEntry e) => e.id == id) ||
        await File(p.join(_modelsDir, '$id.gguf')).exists()) {
      id = '$baseId-${suffix++}';
    }

    final String fileName = '$id.gguf';
    final File target = File(p.join(_modelsDir, fileName));
    final File staging = File(p.join(_modelsDir, '$id.gguf.importing'));
    try {
      await source.copy(staging.path);
      final int copied = await staging.length();
      if (copied != size) {
        throw AppException(
          AppError.ioFailure,
          '复制后大小不一致：$copied != $size',
        );
      }
      await staging.rename(target.path);
    } on AppException {
      await _quietDelete(staging);
      rethrow;
    } on FileSystemException catch (error) {
      await _quietDelete(staging);
      throw AppException(AppError.ioFailure, error.message);
    }

    final ModelManifestEntry entry = ModelManifestEntry(
      id: id,
      file: fileName,
      sha256: hash,
      quantization: _guessQuantization(fileName),
      nCtx: 2048,
      license: '',
      displayName: displayName ?? p.basenameWithoutExtension(sourcePath),
      tier: tier,
      sizeBytes: size,
      source: ModelSource.imported,
      family: _guessFamily(fileName),
      addedAt: _today(),
      verifiedAt: _today(),
    );
    final ModelManifest updated = manifest.copyWith(
      models: <ModelManifestEntry>[...manifest.models, entry],
      defaultId: manifest.defaultId ?? id,
    );
    try {
      await updated.save(_modelsDir);
    } on AppException {
      await _quietDelete(target);
      rethrow;
    }
    _manifest = updated;

    _verifiedIds.add(id);
    await _rebuildModels();
    _diagnostics?.mark('model_import', attrs: <String, Object?>{
      'model_id': id,
      'size_bytes': size,
      'tier': tier.id,
    });
    for (final ModelInfo info in _models) {
      if (info.id == id) {
        return info;
      }
    }
    // 理论上不会走到这里；保底返回一份与清单一致的信息。
    return ModelInfo(
      id: id,
      displayName: entry.title,
      fileName: fileName,
      sha256: hash,
      quantization: entry.quantization,
      nCtx: entry.nCtx,
      license: entry.license,
      tier: tier,
      sizeBytes: size,
      source: ModelSource.imported,
      verified: true,
    );
  }

  @override
  Future<void> removeModel(String id) async {
    _ensureIdle('卸载模型');
    if (_currentId == id) {
      throw const AppException(
        AppError.configInvalid,
        '当前模型正在使用，先切换到其他模型再删除',
      );
    }
    final ModelManifest manifest = await _loadManifest();
    ModelManifestEntry? entry;
    for (final ModelManifestEntry item in manifest.models) {
      if (item.id == id) {
        entry = item;
        break;
      }
    }
    final File file = File(p.join(_modelsDir, entry?.file ?? '$id.gguf'));
    if (await file.exists()) {
      try {
        await file.delete();
      } on FileSystemException catch (error) {
        throw AppException(AppError.ioFailure, error.message);
      }
    }
    if (entry != null) {
      final List<ModelManifestEntry> remaining = manifest.models
          .where((ModelManifestEntry e) => e.id != id)
          .toList();
      final String? defaultId = manifest.defaultId == id
          ? (remaining.isEmpty ? null : remaining.first.id)
          : manifest.defaultId;
      final ModelManifest updated =
          manifest.copyWith(models: remaining, defaultId: defaultId);
      await updated.save(_modelsDir);
      _manifest = updated;
    }
    _verifiedIds.remove(id);
    await _rebuildModels();
    _diagnostics?.mark('model_remove', attrs: <String, Object?>{'model_id': id});
  }

  @override
  Future<bool> switchTo(String id) async {
    if (_disposed) {
      return false;
    }
    if (_switchState.isBusy) {
      return false;
    }
    if (_generating) {
      _emitSwitch(ModelSwitchState(
        phase: ModelSwitchPhase.failed,
        targetId: id,
        previousId: _currentId,
        message: '生成中不能切换模型',
      ));
      return false;
    }
    final String? previousId = _currentId;
    final String? previousPath = _modelPath;
    final String? previousName = _modelName;
    _emitSwitch(ModelSwitchState(
      phase: ModelSwitchPhase.validating,
      targetId: id,
      previousId: previousId,
      message: '正在校验目标模型',
    ));
    final Stopwatch watch = Stopwatch()..start();
    try {
      final ModelManifest manifest = await _loadManifest();
      final ModelManifestEntry entry = manifest.modelById(id);
      final String path = await _verifyEntry(entry);
      _emitSwitch(ModelSwitchState(
        phase: ModelSwitchPhase.switching,
        targetId: id,
        previousId: previousId,
        message: '正在加载 ${entry.title}',
      ));
      await _worker?.dispose();
      _worker = null;
      _loadedParameters = null;
      _modelId = id;
      _modelPath = path;
      _modelName = id;
      _currentId = id;
      try {
        await _loadWorker(path, const LlmParameters());
      } on Object catch (error) {
        await _worker?.dispose();
        _worker = null;
        _loadedParameters = null;
        _modelId = previousId;
        _modelPath = previousPath;
        _modelName = previousName;
        _currentId = previousId;
        await _rebuildModels();
        final bool rolledBack = previousPath != null;
        _emitSwitch(ModelSwitchState(
          phase:
              rolledBack ? ModelSwitchPhase.rolledBack : ModelSwitchPhase.failed,
          targetId: id,
          previousId: previousId,
          message: rolledBack
              ? '切换失败，已回滚到 ${previousName ?? previousId}：$error'
              : '切换失败：$error',
        ));
        _setStatus(LlmStatus(
          rolledBack ? LlmStatusKind.ready : LlmStatusKind.error,
          modelName: previousName,
          message: rolledBack
              ? '已回滚到 ${previousName ?? previousId}'
              : '模型切换失败：$error',
        ));
        _diagnostics?.error(error, StackTrace.current, code: 'model_switch');
        return false;
      }
      _verifiedIds.add(id);
      await _rebuildModels();
      watch.stop();
      _emitSwitch(ModelSwitchState(
        phase: ModelSwitchPhase.ready,
        targetId: id,
        previousId: previousId,
        message: '已切换到 ${entry.title}',
      ));
      _setStatus(LlmStatus(
        LlmStatusKind.ready,
        modelName: id,
        message: '已切换到 ${entry.title}',
      ));
      _diagnostics?.mark('model_switch', attrs: <String, Object?>{
        'model_id': id,
        'from_model_id': previousId,
        'switch_ms': watch.elapsedMilliseconds,
      });
      return true;
    } on AppException catch (error) {
      await _rebuildModels();
      _emitSwitch(ModelSwitchState(
        phase:
            previousPath != null ? ModelSwitchPhase.rolledBack : ModelSwitchPhase.failed,
        targetId: id,
        previousId: previousId,
        message: '切换失败：${error.detail ?? error.error.message}',
      ));
      _diagnostics?.error(error, StackTrace.current, code: error.error.code);
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // LlmService
  // ---------------------------------------------------------------------------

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
    final Future<void> future = _bootstrap();
    _initializing = future;
    return future.whenComplete(() => _initializing = null);
  }

  Future<void> _bootstrap() async {
    if (_manifest == null) {
      try {
        await _loadManifest();
        await _rebuildModels();
      } on AppException catch (error) {
        _setStatus(_statusForError(error.error, error.detail));
        return;
      }
    }
    await _validateModel();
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
      final ModelManifest manifest = await _loadManifest();
      final ModelManifestEntry entry = _modelId == null
          ? manifest.defaultModel
          : manifest.modelById(_modelId!);
      final String path = await _verifyEntry(entry);
      _modelId = entry.id;
      _modelPath = path;
      _modelName = entry.id;
      _currentId = entry.id;
      _verifiedIds.add(entry.id);
      _diagnostics?.mark('model_ready', attrs: <String, Object?>{
        'model_id': entry.id,
        'quantization': entry.quantization,
        'license': entry.license,
      });
      await _rebuildModels();
      _setStatus(LlmStatus(
        LlmStatusKind.ready,
        modelName: entry.id,
        message: '模型校验通过',
      ));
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
    if (_switchState.isBusy) {
      controller.add(const LlmErrorEvent(
        AppError.generationFailed,
        detail: '模型切换中，请稍候',
      ));
      controller.close();
      return controller.stream;
    }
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
    return _loadWorker(modelPath, parameters);
  }

  Future<LlmWorker> _loadWorker(
    String modelPath,
    LlmParameters parameters,
  ) async {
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
    await _switchController.close();
    await _modelsController.close();
  }

  // ---------------------------------------------------------------------------
  // 内部工具
  // ---------------------------------------------------------------------------

  void _ensureIdle(String action) {
    if (_switchState.isBusy) {
      throw AppException(AppError.generationFailed, '模型切换中，暂不能$action');
    }
    if (_generating) {
      throw AppException(AppError.generationFailed, '生成中，暂不能$action');
    }
  }

  Future<ModelManifest> _loadManifest() async {
    final ModelManifest manifest = await ModelManifest.load(_modelsDir);
    _manifest = manifest;
    return manifest;
  }

  /// 清单缺失时给一份空清单（导入场景允许从零建立）。
  Future<ModelManifest> _loadManifestOrDefault() async {
    try {
      return await _loadManifest();
    } on AppException catch (error) {
      if (error.error != AppError.configMissing) {
        rethrow;
      }
      const ModelManifest empty = ModelManifest(
        models: <ModelManifestEntry>[],
      );
      _manifest = empty;
      return empty;
    }
  }

  Future<String> _verifyEntry(
    ModelManifestEntry entry, {
    bool force = false,
  }) async {
    final File file = File(p.join(_modelsDir, entry.file));
    if (!await file.exists()) {
      throw AppException(AppError.modelMissing, '模型文件不存在：${file.path}');
    }
    final int length = await file.length();
    final int? expected = entry.sizeBytes;
    if (expected != null && expected != length) {
      throw AppException(
        AppError.modelCorrupted,
        '模型大小不匹配：期望 $expected，实际 $length',
      );
    }
    if (!force && _verifiedIds.contains(entry.id)) {
      return file.path;
    }
    final String actual = await _sha256OfFile(file);
    if (actual != entry.sha256) {
      throw AppException(
        AppError.modelCorrupted,
        'sha256 不匹配：期望 ${entry.sha256}，实际 $actual',
      );
    }
    _verifiedIds.add(entry.id);
    return file.path;
  }

  Future<void> _rebuildModels() async {
    final ModelManifest? manifest = _manifest;
    if (manifest == null) {
      return;
    }
    final List<ModelInfo> list = <ModelInfo>[];
    final Set<String> registered = <String>{};
    for (final ModelManifestEntry entry in manifest.models) {
      registered.add(entry.file.toLowerCase());
      final File file = File(p.join(_modelsDir, entry.file));
      final bool exists = await file.exists();
      final int? size = exists ? await file.length() : entry.sizeBytes;
      list.add(ModelInfo(
        id: entry.id,
        displayName: entry.title,
        fileName: entry.file,
        sha256: entry.sha256,
        quantization: entry.quantization,
        nCtx: entry.nCtx,
        license: entry.license,
        tier: entry.tier,
        parametersB: entry.parametersB,
        sizeBytes: size,
        source: entry.source,
        family: entry.family,
        addedAt: entry.addedAt,
        verifiedAt: entry.verifiedAt,
        verified: exists && _verifiedIds.contains(entry.id),
        isCurrent: entry.id == _currentId,
      ));
    }
    final Directory dir = Directory(_modelsDir);
    if (await dir.exists()) {
      await for (final FileSystemEntity entity in dir.list()) {
        if (entity is! File) {
          continue;
        }
        final String name = p.basename(entity.path);
        final String lower = name.toLowerCase();
        if (!lower.endsWith('.gguf') ||
            lower.endsWith('.importing') ||
            registered.contains(lower)) {
          continue;
        }
        list.add(ModelInfo(
          id: _sanitizeId(p.basenameWithoutExtension(name)),
          displayName: name,
          fileName: name,
          sha256: '',
          quantization: '',
          nCtx: 0,
          license: '',
          sizeBytes: await entity.length(),
          source: ModelSource.imported,
          verified: false,
        ));
      }
    }
    _models
      ..clear()
      ..addAll(list);
    if (!_modelsController.isClosed) {
      _modelsController.add(List<ModelInfo>.unmodifiable(_models));
    }
  }

  void _emitSwitch(ModelSwitchState state) {
    _switchState = state;
    if (!_switchController.isClosed) {
      _switchController.add(state);
    }
  }

  static Future<String> _sha256OfFile(File file) async {
    final Digest digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  static Future<void> _quietDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // 清理失败不影响主流程：临时文件会被下次导入的 id 探测避开。
    }
  }

  static String _sanitizeId(String raw) {
    final String cleaned = raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9._-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    return cleaned.isEmpty ? 'model' : cleaned;
  }

  static String _guessQuantization(String fileName) {
    final String upper = fileName.toUpperCase();
    for (final String quant in <String>[
      'Q2_K',
      'Q3_K_M',
      'Q4_0',
      'Q4_K_M',
      'Q5_K_M',
      'Q6_K',
      'Q8_0',
      'F16',
      'F32',
    ]) {
      if (upper.contains(quant)) {
        return quant;
      }
    }
    return '';
  }

  static String _guessFamily(String fileName) {
    final String lower = fileName.toLowerCase();
    if (lower.contains('qwen3')) {
      return 'qwen3';
    }
    if (lower.contains('qwen2.5')) {
      return 'qwen2.5';
    }
    if (lower.contains('qwen')) {
      return 'qwen';
    }
    if (lower.contains('gemma')) {
      return 'gemma';
    }
    if (lower.contains('stories')) {
      return 'tiny';
    }
    return '';
  }

  static String _today() {
    final DateTime now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${now.year}-${two(now.month)}-${two(now.day)}';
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
