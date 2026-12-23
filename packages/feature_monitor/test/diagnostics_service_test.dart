import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:feature_monitor/src/diagnostics_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSampler implements PlatformSampler {
  @override
  ProcessUsage readUsage() => const ProcessUsage(
        cpuPercent: 1.5,
        workingSetMb: 120,
        privateBytesMb: 90,
      );

  @override
  Future<StartupMarks> readStartup() async =>
      const StartupMarks(processToFirstFrameMs: 120);
}

void main() {
  late Directory dir;
  late DateTime now;
  late DiagnosticsService service;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('diag_service_test_');
    now = DateTime(2026, 1, 1, 12);
    service = DiagnosticsService(
      directory: dir,
      sampler: _FakeSampler(),
      clock: () => now,
    );
  });

  tearDown(() async {
    service.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // 写盘线程可能还持有句柄，忽略清理失败。
      }
    }
  });

  test('同一错误 60 s 内只记 1 条并累加计数', () {
    service.error('模型加载失败', StackTrace.current, code: 'engineInitFailed');
    now = now.add(const Duration(seconds: 30));
    service.error('模型加载失败', StackTrace.current, code: 'engineInitFailed');
    final MetricsSnapshot snapshot = service.snapshot();
    expect(snapshot.errors, hasLength(1));
    expect(snapshot.errors.first.count, 2);
    expect(snapshot.errors.first.code, 'engineInitFailed');
  });

  test('超过 60 s 的同类错误另起一条', () {
    service.error('超时', StackTrace.current, code: 'timeout');
    now = now.add(const Duration(seconds: 61));
    service.error('超时', StackTrace.current, code: 'timeout');
    expect(service.snapshot().errors, hasLength(2));
  });

  test('推理打点进入快照', () {
    service.mark('inference', attrs: <String, Object?>{
      'model_id': 'qwen',
      'first_token_ms': 500,
      'tokens_per_second': 18.5,
      'token_count': 40,
    });
    final MetricsSnapshot snapshot = service.snapshot();
    expect(snapshot.inference, hasLength(1));
    expect(snapshot.inference.first.modelId, 'qwen');
    expect(snapshot.inference.first.tokensPerSecond, 18.5);
    expect(snapshot.overhead.diskBytesWritten, greaterThanOrEqualTo(0));
  });

  test('NoopDiagnostics 不抛错且返回空快照', () {
    const NoopDiagnostics noop = NoopDiagnostics();
    noop.mark('x');
    noop.sample(SampleKind.cpuPercent, 1);
    noop.error('e', null);
    final MetricsSnapshot snapshot = noop.snapshot();
    expect(snapshot.startups, isEmpty);
    expect(snapshot.errors, isEmpty);
    expect(snapshot.frames.frames, 0);
  });
}
