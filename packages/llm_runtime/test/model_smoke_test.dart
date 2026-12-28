import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_runtime/llm_runtime.dart';

/// 真实模型冒烟：走公开 `LlmService` 路径（manifest 校验 → 加载 → 生成）。
///
/// 默认跳过；用环境变量开启：
/// ```powershell
/// $env:LLM_SMOKE_MODELS_DIR="$env:LOCALAPPDATA\f_clinet\models"
/// $env:LLM_SMOKE_MODEL_ID="qwen3-0.6b-q4_k_m"
/// flutter test test/model_smoke_test.dart
/// ```
void main() {
  final String? modelsDir = Platform.environment['LLM_SMOKE_MODELS_DIR'];
  final String modelId =
      Platform.environment['LLM_SMOKE_MODEL_ID'] ?? 'qwen3-0.6b-q4_k_m';
  // Qwen3 默认开 thinking，短输出只会看到 <think>；
  // 用软开关 /no_think 验证"非思考模式"的真实可用文本。
  final String prompt =
      Platform.environment['LLM_SMOKE_PROMPT'] ?? '用一句话介绍你自己。/no_think';
  final String? reason = (modelsDir == null || modelsDir.isEmpty)
      ? '未设置 LLM_SMOKE_MODELS_DIR，跳过真实模型冒烟'
      : (Platform.isWindows ? null : '仅 Windows 运行');

  test(
    '真实模型冒烟：校验 + 加载 + 生成',
    () async {
      final LlmServiceAdapter service = LlmServiceAdapter(
        modelsDir: modelsDir,
        modelId: modelId,
      );
      addTearDown(service.dispose);

      await service.initialize();
      expect(service.status.isReady, isTrue,
          reason: '${service.status.kind.name}: ${service.status.message}');

      final StringBuffer buffer = StringBuffer();
      LlmMetrics? metrics;
      await for (final LlmStreamEvent event in service.generate(
        prompt: prompt,
        parameters: LlmParameters(
          maxTokens:
              int.tryParse(Platform.environment['LLM_SMOKE_MAX_TOKENS'] ?? '') ??
                  256,
          nCtx: 1024,
          nThreads: 6,
          temperature: 0.3,
        ),
      )) {
        switch (event) {
          case LlmTokenEvent():
            buffer.write(event.token);
          case LlmDoneEvent():
            metrics = event.metrics;
          case LlmErrorEvent():
            fail('生成失败：${event.error.code} ${event.error.message}');
        }
      }

      final String text = buffer.toString().trim();
      // ignore: avoid_print
      print('SMOKE model=$modelId tokens=${metrics?.tokenCount} '
          'first=${metrics?.firstTokenMs}ms '
          'tps=${metrics?.tokensPerSecond.toStringAsFixed(1)}');
      // ignore: avoid_print
      print('SMOKE text=$text');
      expect(text, isNotEmpty, reason: '生成结果为空');
      expect(metrics, isNotNull, reason: '没有收到 DoneEvent');
    },
    skip: reason,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
