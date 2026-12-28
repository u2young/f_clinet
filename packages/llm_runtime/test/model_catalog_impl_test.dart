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
  late Directory importDir;
  late String tinyHash;
  late File modelA;
  late File modelB;

  Future<void> writeManifest(Map<String, Object?> json) async {
    await File(p.join(tempDir.path, 'manifest.json'))
        .writeAsString(jsonEncode(json));
  }

  Map<String, Object?> entry(String id, String file, {int? sizeBytes}) {
    return <String, Object?>{
      'id': id,
      'file': file,
      'sha256': tinyHash,
      'quantization': 'F32',
      'nCtx': 512,
      'license': 'test',
      if (sizeBytes != null) 'sizeBytes': sizeBytes,
    };
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('llm_catalog_test_');
    importDir = await Directory(p.join(tempDir.path, 'import_src')).create();
    modelA = File(p.join(tempDir.path, 'model-a.gguf'));
    modelB = File(p.join(tempDir.path, 'model-b.gguf'));
    await File(tinyModelPath()).copy(modelA.path);
    await File(tinyModelPath()).copy(modelB.path);
    tinyHash = (await sha256.bind(modelA.openRead()).first).toString();
    await writeManifest(<String, Object?>{
      'default': 'model-a',
      'models': <Object?>[
        entry('model-a', 'model-a.gguf'),
        entry('model-b', 'model-b.gguf'),
      ],
    });
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      try {
        await tempDir.delete(recursive: true);
      } on FileSystemException {
        // 进程仍持有句柄时忽略清理失败，不影响断言。
      }
    }
  });

  test('发现：清单模型 + 未登记 GGUF 都在列表里', () async {
    await File(tinyModelPath()).copy(p.join(tempDir.path, 'stray.gguf'));

    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();

    expect(adapter.models.length, 3);
    final ModelInfo stray =
        adapter.models.firstWhere((ModelInfo m) => m.fileName == 'stray.gguf');
    expect(stray.verified, isFalse);
    expect(stray.sha256, isEmpty);
    final ModelInfo current = adapter.current!;
    expect(current.id, 'model-a');
    expect(current.isCurrent, isTrue);
    expect(current.verified, isTrue);
  });

  test('导入：复制 + 校验 + 写清单，且不留临时文件', () async {
    final File source = File(p.join(importDir.path, 'my-model-Q4_K_M.gguf'));
    await source.writeAsBytes(List<int>.generate(2048, (int i) => i % 256));
    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();

    final ModelInfo imported = await adapter.importModel(
      source.path,
      displayName: '导入样本',
      tier: ModelTier.light,
    );
    expect(imported.id, 'my-model-q4_k_m');
    expect(imported.verified, isTrue);
    expect(imported.source, ModelSource.imported);
    expect(imported.quantization, 'Q4_K_M');
    expect(imported.sizeBytes, 2048);
    expect(
      File(p.join(tempDir.path, '${imported.id}.gguf')).existsSync(),
      isTrue,
    );

    final ModelManifest reloaded = await ModelManifest.load(tempDir.path);
    final ModelManifestEntry saved = reloaded.modelById(imported.id);
    expect(saved.title, '导入样本');
    expect(saved.tier, ModelTier.light);
    expect(saved.source, ModelSource.imported);
    expect(saved.sizeBytes, 2048);
    expect(
      tempDir.listSync().where(
          (FileSystemEntity e) => e.path.endsWith('.importing')),
      isEmpty,
    );
  });

  test('导入重复：相同 sha256 被拒绝且不新增文件', () async {
    final File source = File(p.join(importDir.path, 'dup.gguf'));
    await source.writeAsBytes(List<int>.generate(1024, (int i) => i % 7));
    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();

    await adapter.importModel(source.path);
    final int before = tempDir
        .listSync()
        .where((FileSystemEntity e) => e.path.endsWith('.gguf'))
        .length;

    await expectLater(
      adapter.importModel(source.path),
      throwsA(isA<AppException>()
          .having((AppException e) => e.error, 'error', AppError.configInvalid)),
    );
    final int after = tempDir
        .listSync()
        .where((FileSystemEntity e) => e.path.endsWith('.gguf'))
        .length;
    expect(after, before);
  });

  test('导入写入失败：返回错误且清理临时文件', () async {
    final File source = File(p.join(importDir.path, 'blocked.gguf'));
    await source.writeAsBytes(<int>[1, 2, 3, 4]);
    // 用同名目录占位，让最终 rename 失败。
    await Directory(p.join(tempDir.path, 'blocked.gguf')).create();

    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();

    await expectLater(
      adapter.importModel(source.path),
      throwsA(isA<AppException>()),
    );
    expect(
      tempDir.listSync().where(
          (FileSystemEntity e) => e.path.endsWith('.importing')),
      isEmpty,
    );
  });

  test('卸载：当前模型受保护，其他模型删除后清单同步', () async {
    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();

    await expectLater(
      adapter.removeModel('model-a'),
      throwsA(isA<AppException>()
          .having((AppException e) => e.error, 'error', AppError.configInvalid)),
    );

    await adapter.removeModel('model-b');
    expect(modelB.existsSync(), isFalse);
    final ModelManifest reloaded = await ModelManifest.load(tempDir.path);
    expect(
      reloaded.models.map((ModelManifestEntry e) => e.id),
      isNot(contains('model-b')),
    );
    expect(adapter.models.any((ModelInfo m) => m.id == 'model-b'), isFalse);
  });

  test('切换成功：状态 ready、当前模型更新、可继续推理', () async {
    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();

    final bool ok = await adapter.switchTo('model-b');
    expect(ok, isTrue, reason: adapter.switchState.message);
    expect(adapter.switchState.phase, ModelSwitchPhase.ready);
    expect(adapter.current?.id, 'model-b');
    expect(adapter.status.isReady, isTrue);

    final StringBuffer text = StringBuffer();
    await for (final LlmStreamEvent event in adapter.generate(
      prompt: 'Once upon a time',
      parameters: const LlmParameters(maxTokens: 8, nCtx: 512, nThreads: 2),
    )) {
      if (event is LlmTokenEvent) {
        text.write(event.token);
      }
      if (event is LlmErrorEvent) {
        fail('切换后推理失败：${event.error.code} ${event.detail}');
      }
    }
    expect(text.toString(), isNotEmpty);
  });

  test('切换失败：回滚到原模型且回滚后可推理', () async {
    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();

    final bool ok = await adapter.switchTo('missing-model');
    expect(ok, isFalse);
    expect(adapter.switchState.phase, ModelSwitchPhase.rolledBack);
    expect(adapter.current?.id, 'model-a');

    final List<LlmStreamEvent> events = await adapter
        .generate(
          prompt: 'Once',
          parameters: const LlmParameters(maxTokens: 4, nCtx: 512, nThreads: 2),
        )
        .toList();
    expect(events.whereType<LlmErrorEvent>(), isEmpty);
  });

  test('压测：20 次切换 RSS 稳定', () async {
    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();
    await adapter.switchTo('model-b');

    final int baseline = ProcessInfo.currentRss;
    for (int i = 0; i < 20; i++) {
      final String target = i.isEven ? 'model-a' : 'model-b';
      final bool ok = await adapter.switchTo(target);
      expect(ok, isTrue,
          reason: '第 $i 次切换到 $target 失败：${adapter.switchState.message}');
    }
    final int after = ProcessInfo.currentRss;
    final double growthMb = (after - baseline) / (1024 * 1024);
    expect(growthMb, lessThan(150),
        reason: '切换 20 次后 RSS 增长 ${growthMb.toStringAsFixed(1)} MB');
  });

  test('manifest 损坏：初始化降级、刷新抛错、切换失败但不崩溃', () async {
    await File(p.join(tempDir.path, 'manifest.json')).writeAsString('{oops');

    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();
    expect(adapter.status.kind, LlmStatusKind.modelMissing);
    expect(adapter.models, isEmpty);

    await expectLater(
      adapter.refresh(),
      throwsA(isA<AppException>()
          .having((AppException e) => e.error, 'error', AppError.configInvalid)),
    );
    final bool ok = await adapter.switchTo('model-a');
    expect(ok, isFalse);
    expect(adapter.switchState.phase, ModelSwitchPhase.failed);
  });

  test('文件占用：删除要么成功要么报 ioFailure，状态保持一致', () async {
    final LlmServiceAdapter adapter = LlmServiceAdapter(modelsDir: tempDir.path);
    addTearDown(adapter.dispose);
    await adapter.initialize();

    final RandomAccessFile handle = await modelB.open(mode: FileMode.read);
    bool removed = false;
    try {
      await adapter.removeModel('model-b');
      removed = true;
    } on AppException catch (error) {
      expect(error.error, AppError.ioFailure);
    } finally {
      await handle.close();
    }
    if (removed) {
      expect(modelB.existsSync(), isFalse);
    } else {
      expect(modelB.existsSync(), isTrue);
      expect(adapter.models.any((ModelInfo m) => m.id == 'model-b'), isTrue);
    }
  });
}
