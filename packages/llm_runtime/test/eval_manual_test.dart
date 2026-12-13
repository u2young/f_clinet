import 'dart:convert';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_runtime/llm_runtime.dart';
import 'package:path/path.dart' as p;

import 'test_support.dart';

/// 20 条中文 prompt 的人工评测采集器（默认跳过）。
///
/// 运行方式（PowerShell）：
///   $env:RUN_LLM_EVAL='1'
///   $env:EVAL_MODEL_ID='qwen2.5-0.5b-instruct-q4_k_m'   # 可选，默认取 manifest.default
///   flutter test test/eval_manual_test.dart
///
/// 结果写入 `docs/eval-p1.md`；“可读/不跑题”需要人工判定后回填。
const List<String> _prompts = <String>[
  '你好，请用一句话介绍你自己。',
  '用三句话说明什么是离线大模型。',
  '把“今天天气不错”翻译成英文。',
  '列出三种适合新手的运动，并各写一句理由。',
  '解释一下什么是 CPU 和 GPU 的区别。',
  '帮我写一条 20 字以内的生日祝福。',
  '如何在一个月内养成早睡的习惯？给出三条建议。',
  '用简单的语言解释“递归”。',
  '写一个关于小猫的短故事，不超过 80 字。',
  '“苹果”这个词有哪几种含义？各举一例。',
  '把下面这句话改得更礼貌：你把这个文件发给我。',
  '计算 17 加 25 等于多少，并说明计算过程。',
  '给一家咖啡店起三个名字，并说明寓意。',
  '用表格形式对比键盘和鼠标的用途。',
  '写一段 50 字左右的产品介绍：便携式充电宝。',
  '如果明天下雨，出门需要准备什么？',
  '解释“光合作用”并用一个生活例子类比。',
  '把“请勿吸烟”改写成一句温和的提示语。',
  '写一封 60 字左右的请假邮件，理由是发烧。',
  '用一句话总结：坚持阅读能带来哪些长期收益。',
];

void main() {
  final bool enabled = Platform.environment['RUN_LLM_EVAL'] == '1';
  final String? modelId = Platform.environment['EVAL_MODEL_ID'];
  final String modelsDir =
      Platform.environment['F_CLINET_MODELS_DIR'] ?? _defaultModelsDir();

  test(
    '20 条中文 prompt 生成并归档',
    () async {
      final LlmServiceAdapter service = LlmServiceAdapter(
        modelsDir: modelsDir,
        modelId: modelId,
      );
      await service.initialize();
      expect(service.status.kind, LlmStatusKind.ready,
          reason: service.status.message);
      final List<List<String>> rows = <List<String>>[];
      for (int i = 0; i < _prompts.length; i++) {
        final StringBuffer output = StringBuffer();
        LlmMetrics? metrics;
        await for (final LlmStreamEvent event in service.generate(
          prompt: _prompts[i],
          parameters:
              const LlmParameters(maxTokens: 128, nCtx: 1024, nThreads: 6),
        )) {
          if (event is LlmTokenEvent) {
            output.write(event.token);
          } else if (event is LlmDoneEvent) {
            metrics = event.metrics;
          } else if (event is LlmErrorEvent) {
            output.write('[错误 ${event.error.code} ${event.error.message}]');
          }
        }
        final String text = output.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
        rows.add(<String>[
          '${i + 1}',
          _prompts[i],
          text.isEmpty ? '(空)' : text,
          metrics == null
              ? '-'
              : '${metrics.firstTokenMs}ms / '
                  '${metrics.tokensPerSecond.toStringAsFixed(1)} tok/s / '
                  '${metrics.tokenCount} tokens',
        ]);
      }
      await service.dispose();
      await _writeReport(modelsDir, service.status.modelName ?? modelId ?? 'unknown', rows);
      expect(rows.length, _prompts.length);
    },
    skip: enabled ? skipUnlessWindows : '设置 RUN_LLM_EVAL=1 后运行人工评测',
    timeout: const Timeout(Duration(minutes: 40)),
  );
}

String _defaultModelsDir() {
  final Map<String, String> env = Platform.environment;
  final String? localAppData = env['LOCALAPPDATA'];
  if (Platform.isWindows && localAppData != null) {
    return p.join(localAppData, 'f_clinet', 'models');
  }
  return p.join(env['HOME'] ?? Directory.systemTemp.path, '.f_clinet', 'models');
}

Future<void> _writeReport(
  String modelsDir,
  String modelName,
  List<List<String>> rows,
) async {
  final Directory repo = repoRoot();
  final StringBuffer buffer = StringBuffer()
    ..writeln('# P3 中文对话评测（20 条）')
    ..writeln()
    ..writeln('- 日期：${DateTime.now().toIso8601String()}')
    ..writeln('- 模型：`$modelName`')
    ..writeln('- 模型目录：`$modelsDir`')
    ..writeln('- 参数：temperature 0.7 / maxTokens 128 / nCtx 1024 / nThreads 6')
    ..writeln('- 采集方式：`packages/llm_runtime/test/eval_manual_test.dart`')
    ..writeln()
    ..writeln('| # | Prompt | 输出 | 指标（首字 / 速度 / tokens） | 可读 | 不跑题 |')
    ..writeln('|---|---|---|---|---|---|');
  for (final List<String> row in rows) {
    final String escaped = row[2].replaceAll('|', '\\|');
    buffer.writeln('| ${row[0]} | ${row[1]} | $escaped | ${row[3]} | 待判定 | 待判定 |');
  }
  buffer
    ..writeln()
    ..writeln('> 可读/不跑题两列由人工回填；通过标准：≥16/20。');
  final File report = File(p.join(repo.path, 'docs', 'eval-p1.md'));
  await report.parent.create(recursive: true);
  await report.writeAsString(buffer.toString());
  // 便于在测试输出里直接看到归档位置。
  // ignore: avoid_print
  print('评测已写入 ${report.path}');
  // 附带输出一份 JSON，便于后续做自动统计。
  await File(p.join(repo.path, 'docs', 'eval-p1.json')).writeAsString(
    const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'model': modelName,
      'date': DateTime.now().toIso8601String(),
      'rows': rows,
    }),
  );
}
