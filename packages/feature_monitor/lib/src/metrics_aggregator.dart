import 'package:core_contract/core_contract.dart';

/// 把一段帧耗时（ms）聚合为 [FrameStats]。
///
/// 口径：卡顿 = 单帧耗时 > 33 ms；分桶为 <8 / 8–16 / 16–33 / >33。
FrameStats aggregateFrames(List<double> durationsMs) {
  if (durationsMs.isEmpty) {
    return FrameStats.empty;
  }
  final List<double> sorted = List<double>.of(durationsMs)..sort();
  double sum = 0;
  int lt8 = 0;
  int m8to16 = 0;
  int m16to33 = 0;
  int gt33 = 0;
  for (final double value in durationsMs) {
    sum += value;
    if (value < 8) {
      lt8++;
    } else if (value < 16) {
      m8to16++;
    } else if (value <= 33) {
      m16to33++;
    } else {
      gt33++;
    }
  }
  return FrameStats(
    frames: durationsMs.length,
    avgMs: sum / durationsMs.length,
    p95Ms: percentile95(sorted),
    maxMs: sorted.last,
    jankCount: gt33,
    lt8: lt8,
    m8to16: m8to16,
    m16to33: m16to33,
    gt33: gt33,
  );
}

/// P95；[sorted] 必须已升序排列。
double percentile95(List<double> sorted) {
  if (sorted.isEmpty) {
    return 0;
  }
  final int index = ((sorted.length - 1) * 0.95).round();
  return sorted[index];
}
