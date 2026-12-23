import 'package:core_contract/core_contract.dart';
import 'package:feature_monitor/src/degrade_policy.dart';
import 'package:feature_monitor/src/metrics_aggregator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('帧聚合：分桶、P95 与卡顿数', () {
    final FrameStats stats = aggregateFrames(<double>[5, 10, 20, 40]);
    expect(stats.frames, 4);
    expect(stats.lt8, 1);
    expect(stats.m8to16, 1);
    expect(stats.m16to33, 1);
    expect(stats.gt33, 1);
    expect(stats.jankCount, 1);
    expect(stats.maxMs, 40);
    expect(stats.avgMs, closeTo(18.75, 0.001));
    expect(stats.p95Ms, 40);
  });

  test('帧聚合：空输入返回空统计', () {
    expect(aggregateFrames(const <double>[]).frames, 0);
  });

  test('降级策略：连续 10 次慢采样后降频', () {
    final DegradePolicy policy = DegradePolicy();
    for (int i = 0; i < 9; i++) {
      expect(policy.record(5), isFalse);
    }
    expect(policy.record(5), isTrue, reason: '第 10 次连续超标应触发降级');
    expect(policy.degraded, isTrue);
    expect(policy.reason, contains('0.2 Hz'));
    expect(policy.p95Ms, closeTo(5, 0.001));
  });

  test('降级策略：偶发慢采样不触发', () {
    final DegradePolicy policy = DegradePolicy();
    for (int i = 0; i < 30; i++) {
      policy.record(i.isEven ? 0.2 : 5);
    }
    expect(policy.degraded, isFalse);
  });
}
