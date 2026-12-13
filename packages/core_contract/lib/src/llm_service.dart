import 'package:flutter/foundation.dart';

import 'app_error.dart';

/// 生成参数。
///
/// 放在契约层的原因：设置页负责写入、对话页与能力模块负责读取，
/// 但两者不允许互相 import，只能共享这一份纯数据。
@immutable
class LlmParameters {
  const LlmParameters({
    this.temperature = 0.7,
    this.topP = 0.95,
    this.topK = 40,
    this.maxTokens = 256,
    this.nCtx = 2048,
    this.nThreads = 0,
  });

  /// 配置键：设置页写入、对话页读取，两端使用同一常量。
  static const String storageKey = 'llm.parameters';

  /// 采样温度。
  final double temperature;

  /// nucleus 采样阈值。
  final double topP;

  /// top-k 采样数量。
  final int topK;

  /// 单轮最大生成 token 数。
  final int maxTokens;

  /// 上下文窗口；改动后需要重新加载引擎。
  final int nCtx;

  /// 推理线程数；0 表示由引擎取默认值。
  final int nThreads;

  factory LlmParameters.fromJson(Map<String, Object?> json) {
    double readDouble(String key, double fallback) {
      final Object? value = json[key];
      return value is num ? value.toDouble() : fallback;
    }

    int readInt(String key, int fallback) {
      final Object? value = json[key];
      return value is num ? value.toInt() : fallback;
    }

    return LlmParameters(
      temperature: readDouble('temperature', 0.7).clamp(0.0, 2.0).toDouble(),
      topP: readDouble('topP', 0.95).clamp(0.05, 1.0).toDouble(),
      topK: readInt('topK', 40).clamp(1, 200),
      maxTokens: readInt('maxTokens', 256).clamp(1, 4096),
      nCtx: readInt('nCtx', 2048).clamp(128, 32768),
      nThreads: readInt('nThreads', 0).clamp(0, 64),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'temperature': temperature,
        'topP': topP,
        'topK': topK,
        'maxTokens': maxTokens,
        'nCtx': nCtx,
        'nThreads': nThreads,
      };

  LlmParameters copyWith({
    double? temperature,
    double? topP,
    int? topK,
    int? maxTokens,
    int? nCtx,
    int? nThreads,
  }) {
    return LlmParameters(
      temperature: temperature ?? this.temperature,
      topP: topP ?? this.topP,
      topK: topK ?? this.topK,
      maxTokens: maxTokens ?? this.maxTokens,
      nCtx: nCtx ?? this.nCtx,
      nThreads: nThreads ?? this.nThreads,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LlmParameters &&
        other.temperature == temperature &&
        other.topP == topP &&
        other.topK == topK &&
        other.maxTokens == maxTokens &&
        other.nCtx == nCtx &&
        other.nThreads == nThreads;
  }

  @override
  int get hashCode =>
      Object.hash(temperature, topP, topK, maxTokens, nCtx, nThreads);

  @override
  String toString() {
    return 'LlmParameters(temp=$temperature, topP=$topP, topK=$topK, '
        'maxTokens=$maxTokens, nCtx=$nCtx, nThreads=$nThreads)';
  }
}

/// 推理能力当前状态。
enum LlmStatusKind {
  idle('空闲'),
  validating('校验模型'),
  loading('加载模型'),
  ready('就绪'),
  modelMissing('未找到模型'),
  checksumMismatch('模型校验失败'),
  error('不可用');

  const LlmStatusKind(this.label);

  final String label;
}

/// 推理能力状态快照。
@immutable
class LlmStatus {
  const LlmStatus(this.kind, {this.message = '', this.modelName});

  final LlmStatusKind kind;

  /// 面向用户的补充说明（缺失路径、校验失败原因等）。
  final String message;

  /// 当前模型展示名（来自 manifest 的 id）。
  final String? modelName;

  bool get isReady => kind == LlmStatusKind.ready;

  bool get isBusy =>
      kind == LlmStatusKind.validating || kind == LlmStatusKind.loading;
}

/// 单轮生成指标。
@immutable
class LlmMetrics {
  const LlmMetrics({
    required this.firstTokenMs,
    required this.totalMs,
    required this.tokenCount,
  });

  /// 首 token 延迟；没有任何 token 时为 null。
  final int? firstTokenMs;

  /// 从开始生成到结束的总耗时。
  final int totalMs;

  /// 生成过程中收到的 token 片段数。
  final int tokenCount;

  /// 每秒生成的 token 数（以 [totalMs] 为分母）。
  double get tokensPerSecond =>
      totalMs <= 0 ? 0 : tokenCount * 1000 / totalMs;
}

/// 流式生成事件。
sealed class LlmStreamEvent {
  const LlmStreamEvent();
}

/// 一段增量文本。
final class LlmTokenEvent extends LlmStreamEvent {
  const LlmTokenEvent(this.token);

  final String token;
}

/// 本轮正常结束，携带指标。
final class LlmDoneEvent extends LlmStreamEvent {
  const LlmDoneEvent(this.metrics);

  final LlmMetrics metrics;
}

/// 本轮失败或被取消；取消对应 [AppError.generationCancelled]。
final class LlmErrorEvent extends LlmStreamEvent {
  const LlmErrorEvent(this.error, {this.detail});

  final AppError error;
  final String? detail;
}

/// 本地推理能力契约。
///
/// 实现细节（引擎、文件格式、线程模型）一律不出现在本接口里：
/// 对话模块只按事件消费，能力模块被删除时调用方拿 null 降级即可。
abstract interface class LlmService {
  /// 当前状态快照。
  LlmStatus get status;

  /// 状态变化流（初始化、加载完成、失败等）。
  Stream<LlmStatus> get statusChanges;

  /// 校验模型并加载引擎；幂等，可重复调用。
  Future<void> initialize();

  /// 发起一轮流式生成。
  ///
  /// [parameters] 由调用方（对话页/设置页）提供，能力模块不读取配置文件。
  Stream<LlmStreamEvent> generate({
    required String prompt,
    String? systemPrompt,
    LlmParameters parameters = const LlmParameters(),
  });

  /// 请求停止当前生成；未在生成时调用是空操作。
  Future<void> cancel();

  /// 释放引擎；重复调用安全。
  Future<void> dispose();
}
