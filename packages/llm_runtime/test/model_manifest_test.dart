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
  late File modelFile;
  late String modelHash;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('llm_manifest_test_');
    modelFile = File(p.join(tempDir.path, 'tiny.gguf'));
    await File(tinyModelPath()).copy(modelFile.path);
    modelHash = (await sha256.bind(modelFile.openRead()).first).toString();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> writeManifest(Object json) async {
    await File(p.join(tempDir.path, 'manifest.json'))
        .writeAsString(jsonEncode(json));
  }

  Map<String, Object?> validManifest({String? hash}) => <String, Object?>{
        'default': 'tiny',
        'models': <Object?>[
          <String, Object?>{
            'id': 'tiny',
            'file': 'tiny.gguf',
            'sha256': hash ?? modelHash,
            'quantization': 'F32',
            'nCtx': 512,
            'license': 'test',
          },
        ],
      };

  test('合法 manifest 校验通过并返回模型路径', () async {
    await writeManifest(validManifest());
    final ModelManifest manifest = await ModelManifest.load(tempDir.path);
    final String path =
        await ModelManifest.verifyModel(tempDir.path, manifest.defaultModel);
    expect(path, modelFile.path);
  });

  test('manifest 缺失时为 configMissing', () async {
    await expectLater(
      ModelManifest.load(tempDir.path),
      throwsA(isA<AppException>()
          .having((AppException e) => e.error, 'error', AppError.configMissing)),
    );
  });

  test('manifest 不是合法 JSON 时为 configInvalid', () async {
    await File(p.join(tempDir.path, 'manifest.json')).writeAsString('{oops');
    await expectLater(
      ModelManifest.load(tempDir.path),
      throwsA(isA<AppException>()
          .having((AppException e) => e.error, 'error', AppError.configInvalid)),
    );
  });

  test('manifest 版本不受支持时为 configInvalid', () async {
    await writeManifest(<String, Object?>{
      ...validManifest(),
      'schemaVersion': 99,
    });
    await expectLater(
      ModelManifest.load(tempDir.path),
      throwsA(isA<AppException>()
          .having((AppException e) => e.error, 'error', AppError.configInvalid)
          .having((AppException e) => e.detail, 'detail', contains('99'))),
    );
  });

  test('模型文件缺失时为 modelMissing', () async {
    await writeManifest(validManifest());
    await modelFile.delete();
    final ModelManifest manifest = await ModelManifest.load(tempDir.path);
    await expectLater(
      ModelManifest.verifyModel(tempDir.path, manifest.defaultModel),
      throwsA(isA<AppException>()
          .having((AppException e) => e.error, 'error', AppError.modelMissing)),
    );
  });

  test('sha256 不匹配时为 modelCorrupted', () async {
    await writeManifest(validManifest(hash: ''.padLeft(64, '0')));
    final ModelManifest manifest = await ModelManifest.load(tempDir.path);
    await expectLater(
      ModelManifest.verifyModel(tempDir.path, manifest.defaultModel),
      throwsA(isA<AppException>()
          .having((AppException e) => e.error, 'error', AppError.modelCorrupted)),
    );
  });

  test('旧格式缺少新字段时使用兼容默认值', () async {
    await writeManifest(validManifest());
    final ModelManifest manifest = await ModelManifest.load(tempDir.path);
    final ModelManifestEntry entry = manifest.defaultModel;
    expect(entry.displayName, isNull);
    expect(entry.title, 'tiny');
    expect(entry.tier, ModelTier.standard);
    expect(entry.source, ModelSource.bundled);
    expect(entry.parametersB, 0);
    expect(entry.sizeBytes, isNull);
    expect(entry.family, isEmpty);
  });

  test('新字段可完整解析', () async {
    await writeManifest(<String, Object?>{
      ...validManifest(),
      'models': <Object?>[
        <String, Object?>{
          'id': 'tiny',
          'file': 'tiny.gguf',
          'sha256': modelHash,
          'quantization': 'Q4_K_M',
          'nCtx': 4096,
          'license': 'Apache-2.0',
          'displayName': '测试主档',
          'tier': 'standard',
          'parametersB': 0.6,
          'sizeBytes': 396705472,
          'source': 'downloaded',
          'family': 'qwen3',
          'addedAt': '2026-12-28',
          'verifiedAt': '2026-12-28',
        },
      ],
    });
    final ModelManifest manifest = await ModelManifest.load(tempDir.path);
    final ModelManifestEntry entry = manifest.defaultModel;
    expect(entry.title, '测试主档');
    expect(entry.tier, ModelTier.standard);
    expect(entry.parametersB, 0.6);
    expect(entry.sizeBytes, 396705472);
    expect(entry.source, ModelSource.downloaded);
    expect(entry.family, 'qwen3');
    expect(entry.addedAt, '2026-12-28');
  });

  test('save 后重新加载字段不丢失', () async {
    await writeManifest(validManifest());
    final ModelManifest manifest = await ModelManifest.load(tempDir.path);
    final ModelManifest updated = manifest.copyWith(
      models: <ModelManifestEntry>[
        ModelManifestEntry(
          id: 'tiny',
          file: 'tiny.gguf',
          sha256: modelHash,
          quantization: 'F32',
          nCtx: 512,
          license: 'MIT',
          displayName: '导入的模型',
          tier: ModelTier.light,
          parametersB: 0.5,
          sizeBytes: await modelFile.length(),
          source: ModelSource.imported,
          family: 'qwen2.5',
          addedAt: '2026-12-28',
        ),
      ],
      defaultId: 'tiny',
    );
    await updated.save(tempDir.path);

    final ModelManifest reloaded = await ModelManifest.load(tempDir.path);
    final ModelManifestEntry entry = reloaded.defaultModel;
    expect(entry.title, '导入的模型');
    expect(entry.tier, ModelTier.light);
    expect(entry.source, ModelSource.imported);
    expect(entry.parametersB, 0.5);
    expect(entry.family, 'qwen2.5');
    // 写回的内容仍是合法清单，可继续校验。
    final String path =
        await ModelManifest.verifyModel(tempDir.path, entry);
    expect(path, modelFile.path);
  });
}
