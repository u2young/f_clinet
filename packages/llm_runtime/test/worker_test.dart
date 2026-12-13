import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:llm_runtime/llm_runtime.dart';

import 'test_support.dart';

void main() {
  group('LlmWorker 流式与取消', () {
    late LlmWorker worker;

    setUp(() async {
      worker = await LlmWorker.start(
        modelPath: tinyModelPath(),
        params: const LlmParams(nCtx: 512, nThreads: 2, nBatch: 128),
      );
    });

    tearDown(() async {
      await worker.dispose();
    });

    test('流式生成返回多个 token 片段', () async {
      final List<String> pieces = await worker
          .generate(
            prompt: 'Once upon a time',
            maxTokens: 12,
            temperature: 0,
          )
          .toList();

      expect(pieces, isNotEmpty);
      expect(pieces.join().trim(), isNotEmpty);
    });

    test('生成中取消在 500ms 内生效', () async {
      final Stream<String> stream = worker.generate(
        prompt: 'Once upon a time',
        maxTokens: 4096,
        temperature: 0.9,
        seed: 7,
      );

      final Completer<void> firstToken = Completer<void>();
      final Completer<void> done = Completer<void>();
      final List<String> received = <String>[];

      final StreamSubscription<String> subscription = stream.listen(
        (String piece) {
          received.add(piece);
          if (!firstToken.isCompleted) {
            firstToken.complete();
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!done.isCompleted) {
            done.completeError(error, stackTrace);
          }
        },
        onDone: () {
          if (!done.isCompleted) {
            done.complete();
          }
        },
      );

      await firstToken.future.timeout(const Duration(seconds: 15));

      final Stopwatch stopwatch = Stopwatch()..start();
      worker.cancel();
      await done.future.timeout(const Duration(seconds: 5));
      stopwatch.stop();

      expect(received, isNotEmpty);
      expect(
        stopwatch.elapsedMilliseconds,
        lessThan(500),
        reason: '取消后耗时 ${stopwatch.elapsedMilliseconds}ms',
      );

      await subscription.cancel();
    });
  }, skip: skipUnlessWindows);
}
