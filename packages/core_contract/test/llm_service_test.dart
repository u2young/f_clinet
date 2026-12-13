import 'package:core_contract/core_contract.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LlmParameters', () {
    test('默认值可往返 JSON', () {
      const LlmParameters parameters = LlmParameters();
      final LlmParameters restored =
          LlmParameters.fromJson(parameters.toJson());
      expect(restored, parameters);
    });

    test('缺失字段回退默认值，越界值被夹紧', () {
      final LlmParameters parameters = LlmParameters.fromJson(
        <String, Object?>{
          'temperature': -1,
          'topP': 9,
          'topK': 0,
          'maxTokens': 99999,
          'nCtx': 1,
          'nThreads': 999,
        },
      );
      expect(parameters.temperature, 0);
      expect(parameters.topP, 1);
      expect(parameters.topK, 1);
      expect(parameters.maxTokens, 4096);
      expect(parameters.nCtx, 128);
      expect(parameters.nThreads, 64);

      final LlmParameters empty = LlmParameters.fromJson(<String, Object?>{});
      expect(empty, const LlmParameters());
    });

    test('copyWith 只改指定字段', () {
      const LlmParameters base = LlmParameters();
      final LlmParameters next = base.copyWith(temperature: 0.1, nCtx: 512);
      expect(next.temperature, 0.1);
      expect(next.nCtx, 512);
      expect(next.maxTokens, base.maxTokens);
    });
  });

  test('指标 tok/s 以总耗时计算', () {
    const LlmMetrics metrics = LlmMetrics(
      firstTokenMs: 100,
      totalMs: 1000,
      tokenCount: 20,
    );
    expect(metrics.tokensPerSecond, 20);
  });
}
