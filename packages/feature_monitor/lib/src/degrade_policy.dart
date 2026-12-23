/// 采样降级策略：连续 N 次单次采样耗时超阈值 → 降频。
///
/// 独立成纯类，便于用注入的假数据单测"慢采样是否真的触发降级"。
class DegradePolicy {
  DegradePolicy({
    this.thresholdMs = 2,
    this.consecutive = 10,
    this.maxSamples = 64,
  });

  /// 单次采样耗时阈值（ms）。
  final double thresholdMs;

  /// 连续超标次数。
  final int consecutive;

  /// 保留的历史点数。
  final int maxSamples;

  final List<double> _samples = <double>[];
  final List<double> _recentOvershoot = <double>[];

  bool _degraded = false;
  String? _reason;

  bool get degraded => _degraded;

  String? get reason => _reason;

  /// 记录一次采样耗时；刚刚触发降级时返回 true。
  bool record(double costMs) {
    _samples.add(costMs);
    if (_samples.length > maxSamples) {
      _samples.removeAt(0);
    }
    if (_degraded) {
      return false;
    }
    if (costMs > thresholdMs) {
      _recentOvershoot.add(costMs);
    } else {
      _recentOvershoot.clear();
    }
    if (_recentOvershoot.length >= consecutive) {
      _degraded = true;
      _reason = '单次采样连续 $consecutive 次超过 ${thresholdMs.toStringAsFixed(1)} ms，已降频到 0.2 Hz';
      return true;
    }
    return false;
  }

  /// 采样耗时 P95（ms）。
  double get p95Ms {
    if (_samples.isEmpty) {
      return 0;
    }
    final List<double> sorted = List<double>.of(_samples)..sort();
    final int index = ((sorted.length - 1) * 0.95).round();
    return sorted[index];
  }
}
