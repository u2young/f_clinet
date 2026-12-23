import 'package:flutter/widgets.dart';

/// 诊断数据的 schema 版本。
///
/// 约定：新增字段只增不改；解析端必须容忍缺失字段，因此旧数据永远可读。
const int kDiagnosticsSchemaVersion = 1;

/// 采样类别。键名用于 JSONL 落盘，保持稳定。
enum SampleKind {
  /// CPU 占用，单位：占单核百分比（100 = 单核跑满）。
  cpuPercent('cpu_percent'),

  /// 工作集内存，单位 MB（含共享页）。
  workingSetMb('working_set_mb'),

  /// 私有内存，单位 MB（更接近真实占用）。
  privateBytesMb('private_mb'),

  /// 单帧耗时，单位 ms（build + raster）。
  frameTimeMs('frame_ms');

  const SampleKind(this.key);

  /// 落盘用的稳定键名。
  final String key;
}

/// 启动分段，单位统一为 ms，均相对"进程入口"的单调时长。
///
/// 口径：用 QPC / Stopwatch 等单调时钟；墙钟时间戳只用于对齐，不参与计算。
@immutable
class StartupMarks {
  const StartupMarks({
    this.processToDartMainMs,
    this.dartMainToFrameMs,
    this.processToFirstFrameMs,
    this.processToModelReadyMs,
    this.isWarm = false,
  });

  /// 进程入口 → Dart `main()`。
  final double? processToDartMainMs;

  /// Dart `main()` → 首帧。
  final double? dartMainToFrameMs;

  /// 进程入口 → 首帧（冷启动总时长）。
  final double? processToFirstFrameMs;

  /// 进程入口 → 模型就绪（仅 llm 模块报告时才有）。
  final double? processToModelReadyMs;

  /// 是否热启动（窗口重新激活）。
  final bool isWarm;

  StartupMarks copyWith({
    double? processToDartMainMs,
    double? dartMainToFrameMs,
    double? processToFirstFrameMs,
    double? processToModelReadyMs,
    bool? isWarm,
  }) {
    return StartupMarks(
      processToDartMainMs: processToDartMainMs ?? this.processToDartMainMs,
      dartMainToFrameMs: dartMainToFrameMs ?? this.dartMainToFrameMs,
      processToFirstFrameMs: processToFirstFrameMs ?? this.processToFirstFrameMs,
      processToModelReadyMs: processToModelReadyMs ?? this.processToModelReadyMs,
      isWarm: isWarm ?? this.isWarm,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'schema_version': kDiagnosticsSchemaVersion,
        'process_to_dart_main_ms': processToDartMainMs,
        'dart_main_to_frame_ms': dartMainToFrameMs,
        'process_to_first_frame_ms': processToFirstFrameMs,
        'process_to_model_ready_ms': processToModelReadyMs,
        'is_warm': isWarm,
      };
}

/// 进程资源占用快照。
@immutable
class ProcessUsage {
  const ProcessUsage({
    required this.cpuPercent,
    required this.workingSetMb,
    required this.privateBytesMb,
  });

  /// 占单核百分比（100 = 单核跑满）。
  final double cpuPercent;

  /// 工作集，MB。
  final double workingSetMb;

  /// 私有字节，MB。
  final double privateBytesMb;

  static const ProcessUsage zero =
      ProcessUsage(cpuPercent: 0, workingSetMb: 0, privateBytesMb: 0);
}

/// 一次启动（冷/热）的记录。
@immutable
class StartupRecord {
  const StartupRecord({required this.at, required this.marks});

  final DateTime at;
  final StartupMarks marks;

  Map<String, Object?> toJson() => <String, Object?>{
        'schema_version': kDiagnosticsSchemaVersion,
        'ts': at.toIso8601String(),
        ...marks.toJson(),
      };
}

/// 运行期采样点（CPU / 内存）。
@immutable
class SamplePoint {
  const SamplePoint({required this.at, required this.value});

  final DateTime at;
  final double value;

  Map<String, Object?> toJson(SampleKind kind) => <String, Object?>{
        'schema_version': kDiagnosticsSchemaVersion,
        'ts': at.toIso8601String(),
        'kind': kind.key,
        'value': double.parse(value.toStringAsFixed(2)),
      };
}

/// 一轮推理的指标（与对话页同一份数据）。
@immutable
class InferenceRecord {
  const InferenceRecord({
    required this.at,
    required this.modelId,
    required this.tokenCount,
    required this.tokensPerSecond,
    this.firstTokenMs,
    this.loadMs,
  });

  final DateTime at;
  final String modelId;
  final int tokenCount;
  final double tokensPerSecond;
  final double? firstTokenMs;

  /// 模型加载耗时（本轮触发了加载才有值）。
  final double? loadMs;

  Map<String, Object?> toJson() => <String, Object?>{
        'schema_version': kDiagnosticsSchemaVersion,
        'ts': at.toIso8601String(),
        'model_id': modelId,
        'token_count': tokenCount,
        'tokens_per_second': double.parse(tokensPerSecond.toStringAsFixed(2)),
        'first_token_ms': firstTokenMs,
        'load_ms': loadMs,
      };
}

/// 按签名聚合后的错误。
@immutable
class ErrorGroup {
  const ErrorGroup({
    required this.signature,
    required this.message,
    required this.count,
    required this.firstAt,
    required this.lastAt,
    this.code,
    this.stack,
  });

  final String signature;
  final String message;
  final int count;
  final DateTime firstAt;
  final DateTime lastAt;

  /// 错误码（业务错误才有）。
  final String? code;

  /// 首次出现的堆栈（截断后保留）。
  final String? stack;

  ErrorGroup incremented(DateTime at) => ErrorGroup(
        signature: signature,
        message: message,
        count: count + 1,
        firstAt: firstAt,
        lastAt: at,
        code: code,
        stack: stack,
      );
}

/// 帧时间统计（5 s 窗口聚合）。
@immutable
class FrameStats {
  const FrameStats({
    required this.frames,
    required this.avgMs,
    required this.p95Ms,
    required this.maxMs,
    required this.jankCount,
    required this.lt8,
    required this.m8to16,
    required this.m16to33,
    required this.gt33,
  });

  /// 采样帧数。
  final int frames;

  /// 平均帧耗时，ms。
  final double avgMs;

  /// P95 帧耗时，ms。
  final double p95Ms;

  /// 最长帧，ms。
  final double maxMs;

  /// 卡顿帧数（帧耗时 > 33 ms）。
  final int jankCount;

  /// < 8 ms。
  final int lt8;

  /// 8–16 ms。
  final int m8to16;

  /// 16–33 ms。
  final int m16to33;

  /// > 33 ms。
  final int gt33;

  static const FrameStats empty = FrameStats(
    frames: 0,
    avgMs: 0,
    p95Ms: 0,
    maxMs: 0,
    jankCount: 0,
    lt8: 0,
    m8to16: 0,
    m16to33: 0,
    gt33: 0,
  );

  Map<String, Object?> toJson(DateTime at) => <String, Object?>{
        'schema_version': kDiagnosticsSchemaVersion,
        'ts': at.toIso8601String(),
        'frames': frames,
        'avg_ms': double.parse(avgMs.toStringAsFixed(2)),
        'p95_ms': double.parse(p95Ms.toStringAsFixed(2)),
        'max_ms': double.parse(maxMs.toStringAsFixed(2)),
        'jank': jankCount,
        'lt8': lt8,
        'm8_16': m8to16,
        'm16_33': m16to33,
        'gt33': gt33,
      };
}

/// 监控自身的开销（直接回应"会不会很夸张"）。
@immutable
class OverheadStats {
  const OverheadStats({
    required this.sampleCostP95Ms,
    required this.rssMb,
    required this.diskBytesWritten,
    required this.degraded,
    this.degradeReason,
  });

  /// 单次采样耗时 P95，ms。
  final double sampleCostP95Ms;

  /// 当前进程 RSS，MB。
  final double rssMb;

  /// 本次会话写盘字节数。
  final int diskBytesWritten;

  /// 是否已降级（降频 / 缩缓冲）。
  final bool degraded;

  /// 降级原因（可读）。
  final String? degradeReason;

  static const OverheadStats empty = OverheadStats(
    sampleCostP95Ms: 0,
    rssMb: 0,
    diskBytesWritten: 0,
    degraded: false,
  );
}

/// 面板一次性取数用的快照（只读聚合层）。
@immutable
class MetricsSnapshot {
  const MetricsSnapshot({
    required this.generatedAt,
    required this.startups,
    required this.cpuSeries,
    required this.memorySeries,
    required this.frames,
    required this.inference,
    required this.errors,
    required this.environment,
    required this.overhead,
    this.schemaVersion = kDiagnosticsSchemaVersion,
  });

  final DateTime generatedAt;

  /// 最近 20 次启动。
  final List<StartupRecord> startups;

  /// 近 5 分钟 CPU（1 s 点）。
  final List<SamplePoint> cpuSeries;

  /// 近 5 分钟内存（WorkingSet，MB）。
  final List<SamplePoint> memorySeries;

  /// 最近一个 5 s 窗口的帧统计。
  final FrameStats frames;

  /// 最近 20 轮推理。
  final List<InferenceRecord> inference;

  /// 错误分组（按次数倒序）。
  final List<ErrorGroup> errors;

  /// 设备与版本信息。
  final Map<String, Object?> environment;

  /// 监控自身开销。
  final OverheadStats overhead;

  final int schemaVersion;
}

/// 诊断数据入口。
///
/// 约定：
/// * 所有方法必须是非阻塞的（只写内存环形缓冲，落盘由后台批量完成）；
/// * 监控模块被删除时，调用方通过 `findOrNull` 拿到 null 并退回
///   [NoopDiagnostics]，不得因为缺少实现而崩溃或阻塞。
abstract interface class DiagnosticsSink {
  /// 打点：启动分段、模型就绪、推理结果等。
  void mark(String stage, {Map<String, Object?>? attrs});

  /// 采样：CPU / 内存 / 帧。
  void sample(SampleKind kind, double value);

  /// 错误上报；实现需按签名 + 60 s 窗口合并计数。
  void error(Object error, StackTrace? st, {String? code});

  /// 面板取数。
  MetricsSnapshot snapshot();
}

/// 各平台的采集器：只新增实现，Dart 接口与面板不变。
abstract interface class PlatformSampler {
  /// 读取启动分段（冷 / 热）。
  Future<StartupMarks> readStartup();

  /// 读取当前 CPU / 内存。
  ProcessUsage readUsage();
}

/// 空实现：监控模块缺席时的降级目标，所有方法都是空操作。
class NoopDiagnostics implements DiagnosticsSink {
  const NoopDiagnostics();

  @override
  void mark(String stage, {Map<String, Object?>? attrs}) {}

  @override
  void sample(SampleKind kind, double value) {}

  @override
  void error(Object error, StackTrace? st, {String? code}) {}

  @override
  MetricsSnapshot snapshot() => MetricsSnapshot(
        generatedAt: DateTime.fromMillisecondsSinceEpoch(0),
        startups: const <StartupRecord>[],
        cpuSeries: const <SamplePoint>[],
        memorySeries: const <SamplePoint>[],
        frames: FrameStats.empty,
        inference: const <InferenceRecord>[],
        errors: const <ErrorGroup>[],
        environment: const <String, Object?>{},
        overhead: OverheadStats.empty,
      );
}

/// 设置页的扩展入口：由能力模块提供，删掉模块后设置页自动少一块。
abstract interface class SettingsEntry {
  String get title;

  String get description;

  IconData get icon;

  /// 点击后打开对应页面（模块自己负责导航细节）。
  void open(BuildContext context);
}
