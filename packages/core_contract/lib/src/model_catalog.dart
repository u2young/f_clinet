/// 模型目录契约：发现、导入、卸载与切换。
///
/// 只声明能力与数据，不涉及文件系统与引擎实现；
/// 由 `llm_runtime` 提供实现，`feature_chat` / `feature_compare` 通过
/// [ServiceRegistry.findOrNull] 取用，缺失时隐藏相关入口并降级。
library;

/// 模型档位，用于 UI 分组与默认选择。
enum ModelTier {
  tiny,
  light,
  standard;

  static ModelTier parse(Object? value) {
    return switch (value) {
      'tiny' => ModelTier.tiny,
      'light' => ModelTier.light,
      _ => ModelTier.standard,
    };
  }

  String get id => name;
}

/// 模型来源，决定卸载策略与 UI 提示。
enum ModelSource {
  /// 随安装包提供，卸载后可能被安装程序恢复。
  bundled,

  /// 用户从本地导入，可安全删除。
  imported,

  /// 应用下载，可安全删除。
  downloaded;

  static ModelSource parse(Object? value) {
    return switch (value) {
      'imported' => ModelSource.imported,
      'downloaded' => ModelSource.downloaded,
      _ => ModelSource.bundled,
    };
  }

  String get id => name;
}

/// 切换状态机：idle → validating → switching → ready
/// 失败分支为 rolledBack（已回滚旧模型）或 failed（回滚也失败）。
enum ModelSwitchPhase { idle, validating, switching, ready, rolledBack, failed }

class ModelSwitchState {
  const ModelSwitchState({
    this.phase = ModelSwitchPhase.idle,
    this.targetId,
    this.previousId,
    this.message = '',
  });

  final ModelSwitchPhase phase;

  /// 本次切换目标模型 id。
  final String? targetId;

  /// 切换前的模型 id，用于回滚与提示。
  final String? previousId;
  final String message;

  bool get isBusy =>
      phase == ModelSwitchPhase.validating ||
      phase == ModelSwitchPhase.switching;

  bool get isSettled =>
      phase == ModelSwitchPhase.ready ||
      phase == ModelSwitchPhase.rolledBack ||
      phase == ModelSwitchPhase.failed;

  ModelSwitchState copyWith({
    ModelSwitchPhase? phase,
    String? targetId,
    String? previousId,
    String? message,
  }) {
    return ModelSwitchState(
      phase: phase ?? this.phase,
      targetId: targetId ?? this.targetId,
      previousId: previousId ?? this.previousId,
      message: message ?? this.message,
    );
  }
}

/// 一条可展示的模型信息（清单 + 文件状态合并后的结果）。
class ModelInfo {
  const ModelInfo({
    required this.id,
    required this.displayName,
    required this.fileName,
    required this.sha256,
    required this.quantization,
    required this.nCtx,
    required this.license,
    this.tier = ModelTier.standard,
    this.parametersB = 0,
    this.sizeBytes,
    this.source = ModelSource.bundled,
    this.family = '',
    this.addedAt,
    this.verifiedAt,
    this.verified = false,
    this.isCurrent = false,
  });

  final String id;
  final String displayName;
  final String fileName;
  final String sha256;
  final String quantization;
  final int nCtx;
  final String license;
  final ModelTier tier;

  /// 参数量（单位：十亿），如 0.5 / 0.6。
  final double parametersB;
  final int? sizeBytes;
  final ModelSource source;
  final String family;
  final String? addedAt;
  final String? verifiedAt;

  /// 文件在场且 sha256 已校验通过。
  final bool verified;

  /// 是否为当前加载的模型。
  final bool isCurrent;

  ModelInfo copyWith({bool? verified, bool? isCurrent}) {
    return ModelInfo(
      id: id,
      displayName: displayName,
      fileName: fileName,
      sha256: sha256,
      quantization: quantization,
      nCtx: nCtx,
      license: license,
      tier: tier,
      parametersB: parametersB,
      sizeBytes: sizeBytes,
      source: source,
      family: family,
      addedAt: addedAt,
      verifiedAt: verifiedAt,
      verified: verified ?? this.verified,
      isCurrent: isCurrent ?? this.isCurrent,
    );
  }

  /// 体积展示：未知时返回空串，由 UI 决定占位。
  String get sizeLabel {
    final int? bytes = sizeBytes;
    if (bytes == null || bytes <= 0) {
      return '';
    }
    final double mb = bytes / (1024 * 1024);
    return mb >= 1024
        ? '${(mb / 1024).toStringAsFixed(1)} GB'
        : '${mb.toStringAsFixed(0)} MB';
  }
}

/// 模型目录：实现方负责清单读写、文件校验与加载/释放，
/// 调用方只依赖本接口，不感知文件系统与引擎细节。
abstract interface class ModelCatalog {
  /// 当前已知的模型列表（含未校验项）。
  List<ModelInfo> get models;

  /// 当前模型；尚未确定时为 null。
  ModelInfo? get current;

  ModelSwitchState get switchState;

  /// 切换状态变化（验证中/切换中/成功/回滚）。
  Stream<ModelSwitchState> get switchChanges;

  /// 列表变化（导入、卸载、校验结果更新）。
  Stream<List<ModelInfo>> get modelsChanges;

  /// 首次初始化：读清单、确定当前模型，不强制校验所有文件。
  Future<void> initialize();

  /// 重新扫描目录与清单。
  ///
  /// [verify] 为 true 时对每个模型做 sha256 校验（大文件较慢，按需调用）。
  Future<void> refresh({bool verify = false});

  /// 导入本地 GGUF：复制 → 校验 → 原子改名 → 写入清单。
  ///
  /// 校验失败时不留下任何残余文件，并抛出 [AppException]。
  Future<ModelInfo> importModel(
    String sourcePath, {
    String? displayName,
    ModelTier tier = ModelTier.standard,
  });

  /// 卸载模型；当前正在使用的模型不允许删除。
  Future<void> removeModel(String id);

  /// 切换当前模型；成功返回 true。
  ///
  /// 失败时已回滚到切换前的模型，具体原因见 [switchState]。
  Future<bool> switchTo(String id);
}
