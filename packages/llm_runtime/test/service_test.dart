import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_runtime/llm_runtime.dart';
import 'package:path/path.dart' as p;

import 'test_support.dart';

void main() {
  late Directory tempDir;
  late LlmServiceAdapter service;

  Future<void> prepareModels({String? hash}) async {
    tempDir = await Directory.systemTemp.createTemp('llm_service_test_');
    final File model = File(p.join(tempDir.path, 'tiny.gguf'));
    await File(tinyModelPath()).copy(model.path);
    final String actual =
        (await sha256.bind(model.openRead()).first).toString();
    await File(p.join(tempDir.path, 'manifest.json')).writeAsString(jsonEncode(
      <String, Object?>{
        'default': 'tiny',
        'models': <Object?>[
          <String, Object?>{
            'id': 'tiny',
            'file': 'tiny.gguf',
            'sha256': hash ?? actual,
            'nCtx': 512,
          },
        ],
      },
    ));
    service = LlmServiceAdapter(modelsDir: tempDir.path);
  }

  tearDown(() async {
    await service.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('LlmServiceAdapter', () {
    test('初始化后状态为 ready 并带模型名', () async {
      await prepareModels();
      await service.initialize();
      expect(service.status.kind, LlmStatusKind.ready);
      expect(service.status.modelName, 'tiny');
    });

    test('生成返回增量文本与非空指标', () async {
      await prepareModels();
      final List<LlmStreamEvent> events = await service
          .generate(
            prompt: 'Once upon a time',
            parameters: const LlmParameters(maxTokens: 8, nCtx: 256),
          )
          .toList();
      final String text = events
          .whereType<LlmTokenEvent>()
          .map((LlmTokenEvent e) => e.token)
          .join();
      final LlmMetrics metrics =
          events.whereType<LlmDoneEvent>().single.metrics;
      expect(text.trim(), isNotEmpty);
      expect(metrics.tokenCount, greaterThan(0));
      expect(metrics.firstTokenMs, isNotNull);
    });

    test('取消后返回 generationCancelled 事件', () async {
      await prepareModels();
      final Completer<void> firstToken = Completer<void>();
      final List<LlmStreamEvent> events = <LlmStreamEvent>[];
      final StreamSubscription<LlmStreamEvent> subscription = service
          .generate(
            prompt: 'Once upon a time',
            parameters: const LlmParameters(maxTokens: 64, nCtx: 256),
          )
          .listen((LlmStreamEvent event) {
        events.add(event);
        if (event is LlmTokenEvent && !firstToken.isCompleted) {
          firstToken.complete();
          unawaited(service.cancel());
        }
      });
      await firstToken.future.timeout(const Duration(seconds: 5));
      await subscription.asFuture<void>().timeout(const Duration(seconds: 5));
      final bool cancelled = events
          .whereType<LlmErrorEvent>()
          .any((LlmErrorEvent e) => e.error == AppError.generationCancelled);
      expect(cancelled, isTrue);
    });

    test('模型缺失时降级为 modelMissing 且生成报错', () async {
      await prepareModels();
      // 删除模型但保留 manifest，模拟安装包未带模型。
      await File(p.join(tempDir.path, 'tiny.gguf')).delete();
      await service.initialize();
      expect(service.status.kind, LlmStatusKind.modelMissing);
      final List<LlmStreamEvent> events =
          await service.generate(prompt: 'hello').toList();
      final LlmErrorEvent error = events.whereType<LlmErrorEvent>().single;
      expect(error.error, AppError.modelMissing);
    });

    test('sha256 不匹配时状态为 checksumMismatch 且不生成', () async {
      await prepareModels(hash: ''.padLeft(64, '0'));
      await service.initialize();
      expect(service.status.kind, LlmStatusKind.checksumMismatch);
      final List<LlmStreamEvent> events =
          await service.generate(prompt: 'hello').toList();
      final LlmErrorEvent error = events.whereType<LlmErrorEvent>().single;
      expect(error.error, AppError.modelCorrupted);
    });
  }, skip: skipUnlessWindows);
}
