import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:core_contract/core_contract.dart';
import 'package:core_ui/core_ui.dart';
import 'package:feature_monitor/src/diagnostics_page.dart';
import 'package:feature_monitor/src/diagnostics_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSampler implements PlatformSampler {
  @override
  ProcessUsage readUsage() => ProcessUsage.zero;

  @override
  Future<StartupMarks> readStartup() async => const StartupMarks();
}

class _FakeSink implements DiagnosticsSink {
  @override
  void mark(String stage, {Map<String, Object?>? attrs}) {}

  @override
  void sample(SampleKind kind, double value) {}

  @override
  void error(Object error, StackTrace? st, {String? code}) {}

  @override
  MetricsSnapshot snapshot() => MetricsSnapshot(
        generatedAt: DateTime(2026, 1, 1, 12),
        startups: <StartupRecord>[
          StartupRecord(
            at: DateTime(2026, 1, 1, 12),
            marks: const StartupMarks(
              processToDartMainMs: 200,
              dartMainToFrameMs: 100,
              processToFirstFrameMs: 300,
            ),
          ),
        ],
        cpuSeries: <SamplePoint>[
          SamplePoint(at: DateTime(2026, 1, 1, 12), value: 3),
        ],
        memorySeries: <SamplePoint>[
          SamplePoint(at: DateTime(2026, 1, 1, 12), value: 88),
        ],
        frames: const FrameStats(
          frames: 10,
          avgMs: 5,
          p95Ms: 12,
          maxMs: 20,
          jankCount: 0,
          lt8: 9,
          m8to16: 1,
          m16to33: 0,
          gt33: 0,
        ),
        inference: <InferenceRecord>[
          InferenceRecord(
            at: DateTime(2026, 1, 1, 12),
            modelId: 'tiny',
            tokenCount: 10,
            tokensPerSecond: 20,
            firstTokenMs: 500,
          ),
        ],
        errors: <ErrorGroup>[
          ErrorGroup(
            signature: 'e|x',
            message: '示例错误',
            count: 2,
            firstAt: DateTime(2026, 1, 1, 12),
            lastAt: DateTime(2026, 1, 1, 12),
            code: 'e',
          ),
        ],
        environment: const <String, Object?>{'os': 'Windows 10.0'},
        overhead: const OverheadStats(
          sampleCostP95Ms: 0.4,
          rssMb: 88,
          diskBytesWritten: 1024,
          degraded: false,
        ),
      );
}

void main() {
  testWidgets('面板展示 7 个区块', (WidgetTester tester) async {
    final ServiceRegistry registry = ServiceRegistry();
    registry.register<DiagnosticsSink>(_FakeSink());
    await tester.pumpWidget(
      AppScope(
        registry: registry,
        child: const MaterialApp(home: Scaffold(body: DiagnosticsPage())),
      ),
    );
    await tester.pump();
    for (final String title in <String>[
      '启动',
      '运行',
      '流畅度',
      '推理',
      '错误',
      '环境',
      '自查',
    ]) {
      expect(find.text(title), findsWidgets, reason: '缺少区块：$title');
    }
    expect(find.text('导出诊断包'), findsOneWidget);
    // 释放页面里的 1 s 刷新定时器。
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('导出诊断包并脱敏用户名路径', () async {
    final Directory dir =
        await Directory.systemTemp.createTemp('diagnostics_export_test_');
    final DiagnosticsService service = DiagnosticsService(
      directory: dir,
      sampler: _FakeSampler(),
      clock: DateTime.now,
    );
    service.error('失败路径 C:\\Users\\HRZ-H\\secret.txt', null, code: 'io');
    service.mark('inference', attrs: <String, Object?>{
      'model_id': 'tiny',
      'first_token_ms': 100,
      'tokens_per_second': 10,
      'token_count': 5,
    });
    await service.flush();

    final String path = await service.exportBundle();
    final List<int> bytes = await File(path).readAsBytes();
    final Archive archive = ZipDecoder().decodeBytes(bytes);
    final Set<String> names =
        archive.files.map((ArchiveFile file) => file.name).toSet();
    expect(names, contains('README.txt'));
    expect(names, contains('environment.json'));
    expect(names.any((String name) => name.startsWith('errors_')), isTrue);
    expect(names.any((String name) => name.startsWith('inference_')), isTrue);

    final ArchiveFile errorFile = archive.files.firstWhere(
      (ArchiveFile file) => file.name.startsWith('errors_'),
    );
    final String content =
        utf8.decode(errorFile.content as List<int>, allowMalformed: true);
    expect(content, isNot(contains('HRZ-H')), reason: '用户目录必须脱敏');
    expect(content, contains('<user>'));
    expect(content, contains('"schema_version":1'));

    service.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // 忽略句柄占用导致的清理失败。
      }
    }
  });
}
