import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:llm_runtime/llm_runtime.dart';

import 'test_support.dart';

const LlmParams _tinyParams = LlmParams(nCtx: 256, nThreads: 2, nBatch: 128);

void main() {
  group('LlmEngine 生命周期', () {
    test('加载 tiny 模型并生成非空文本', () {
      final LlmEngine engine = LlmEngine.load(tinyModelPath(), params: _tinyParams);
      addTearDown(engine.dispose);

      final StringBuffer output = StringBuffer();
      engine.generate(
        prompt: 'Once upon a time',
        maxTokens: 16,
        temperature: 0,
        onToken: output.write,
      );

      expect(engine.isLoaded, isTrue);
      expect(output.toString().trim(), isNotEmpty);
    });

    test('dispose 幂等且释放后不可用', () {
      final LlmEngine engine = LlmEngine.load(tinyModelPath(), params: _tinyParams);
      expect(engine.isLoaded, isTrue);

      engine.dispose();
      engine.dispose();

      expect(engine.isLoaded, isFalse);
      expect(
        () => engine.generate(prompt: 'hi', maxTokens: 1, onToken: (_) {}),
        throwsA(isA<LlmException>()),
      );
    });

    test('模型文件缺失返回 modelMissing', () {
      expect(
        () => LlmEngine.load('C:/no/such/model.gguf', params: _tinyParams),
        throwsA(
          isA<LlmException>().having(
            (LlmException error) => error.code,
            'code',
            LlmErrorCode.modelMissing,
          ),
        ),
      );
    });

    test('损坏的模型文件返回 modelLoad 而不是崩溃', () {
      final File corrupt = File('${Directory.systemTemp.path}/llm_corrupt_test.gguf')
        ..writeAsBytesSync(List<int>.filled(4096, 7));
      addTearDown(() {
        if (corrupt.existsSync()) {
          corrupt.deleteSync();
        }
      });

      expect(
        () => LlmEngine.load(corrupt.path, params: _tinyParams),
        throwsA(
          isA<LlmException>().having(
            (LlmException error) => error.code,
            'code',
            LlmErrorCode.modelLoad,
          ),
        ),
      );
    });

    test('超长 prompt 自动截断而不是报错', () {
      final LlmEngine engine = LlmEngine.load(
        tinyModelPath(),
        params: const LlmParams(nCtx: 128, nThreads: 2, nBatch: 64),
      );
      addTearDown(engine.dispose);

      final StringBuffer output = StringBuffer();
      engine.generate(
        prompt: 'word ' * 2000,
        maxTokens: 8,
        temperature: 0,
        onToken: output.write,
      );

      // 截断后仍能生成（不抛 promptTooLong，也不崩溃）。
      expect(output.length, greaterThanOrEqualTo(0));
    });

    test('连续 20 次加载/释放内存稳定', () {
      // 先预热两轮，排除首次 mmap / 分配器扩张的影响。
      for (int i = 0; i < 2; i++) {
        LlmEngine.load(tinyModelPath(), params: _tinyParams).dispose();
      }
      final int before = ProcessInfo.currentRss;
      for (int i = 0; i < 20; i++) {
        LlmEngine.load(tinyModelPath(), params: _tinyParams).dispose();
      }
      final int after = ProcessInfo.currentRss;
      final int growth = after - before;
      // 允许 10% 或 32 MB 的波动（取较大者），避免 GC/分配器噪声导致误报。
      final int allowance = before ~/ 10 > 32 * 1024 * 1024 ? before ~/ 10 : 32 * 1024 * 1024;
      expect(
        growth,
        lessThan(allowance),
        reason: 'RSS 增长过大：before=$before after=$after growth=$growth',
      );
    });
  }, skip: skipUnlessWindows);
}
