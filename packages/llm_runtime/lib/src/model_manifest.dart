import 'dart:convert';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// `manifest.json` 里的一条模型描述。
class ModelManifestEntry {
  const ModelManifestEntry({
    required this.id,
    required this.file,
    required this.sha256,
    this.quantization = '',
    this.nCtx = 2048,
    this.license = '',
  });

  final String id;
  final String file;
  final String sha256;
  final String quantization;
  final int nCtx;
  final String license;
}

/// 模型清单：文件缺失、格式非法、sha256 不匹配分别映射到不同错误码。
///
/// 清单与模型一起放在应用数据目录的 `models/` 下，格式见仓库
/// `models/manifest.json`。校验只依赖标准库 + crypto，不引入引擎细节。
class ModelManifest {
  const ModelManifest({
    required this.models,
    this.defaultId,
    this.schemaVersion = supportedSchemaVersion,
  });

  /// 应用支持的清单版本；安装包与模型包必须一致。
  static const int supportedSchemaVersion = 1;

  final List<ModelManifestEntry> models;
  final String? defaultId;
  final int schemaVersion;

  /// 默认模型：优先清单里的 `default`，否则取第一条。
  ModelManifestEntry get defaultModel {
    final String? id = defaultId;
    if (id != null) {
      for (final ModelManifestEntry entry in models) {
        if (entry.id == id) {
          return entry;
        }
      }
    }
    if (models.isEmpty) {
      throw const AppException(AppError.configInvalid, 'manifest 里没有任何模型');
    }
    return models.first;
  }

  /// 按 id 取模型；不存在时抛 [AppException]。
  ModelManifestEntry modelById(String id) {
    for (final ModelManifestEntry entry in models) {
      if (entry.id == id) {
        return entry;
      }
    }
    throw AppException(AppError.configInvalid, 'manifest 里没有模型 $id');
  }

  /// 读取并解析 `<modelsDir>/manifest.json`。
  static Future<ModelManifest> load(String modelsDir) async {
    final File file = File(p.join(modelsDir, 'manifest.json'));
    if (!await file.exists()) {
      throw AppException(
        AppError.configMissing,
        '未找到模型清单：${file.path}。请重新安装应用，或把模型与 manifest.json 放入该目录',
      );
    }
    final String raw;
    try {
      raw = await file.readAsString();
    } on FileSystemException catch (error) {
      throw AppException(AppError.ioFailure, error.message);
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (error) {
      throw AppException(AppError.configInvalid, 'manifest 不是合法 JSON：${error.message}');
    }
    if (decoded is! Map<String, Object?>) {
      throw const AppException(AppError.configInvalid, 'manifest 顶层必须是对象');
    }
    final Object? schemaValue = decoded['schemaVersion'];
    final int schemaVersion = schemaValue is num ? schemaValue.toInt() : 1;
    if (schemaVersion != supportedSchemaVersion) {
      throw AppException(
        AppError.configInvalid,
        'manifest 版本 $schemaVersion 不受支持，应用要求 $supportedSchemaVersion',
      );
    }
    final Object? modelsValue = decoded['models'];
    if (modelsValue is! List<Object?>) {
      throw const AppException(AppError.configInvalid, 'manifest.models 必须是数组');
    }
    final List<ModelManifestEntry> models = <ModelManifestEntry>[];
    for (final Object? item in modelsValue) {
      if (item is! Map<String, Object?>) {
        throw const AppException(AppError.configInvalid, 'manifest.models 的元素必须是对象');
      }
      final Object? id = item['id'];
      final Object? fileValue = item['file'];
      final Object? hash = item['sha256'];
      if (id is! String || fileValue is! String || hash is! String) {
        throw const AppException(
          AppError.configInvalid,
          '每条模型必须包含字符串字段 id / file / sha256',
        );
      }
      final Object? nCtx = item['nCtx'];
      models.add(ModelManifestEntry(
        id: id,
        file: fileValue,
        sha256: hash.toLowerCase(),
        quantization: item['quantization'] is String
            ? item['quantization']! as String
            : '',
        nCtx: nCtx is num ? nCtx.toInt() : 2048,
        license: item['license'] is String ? item['license']! as String : '',
      ));
    }
    return ModelManifest(
      models: List<ModelManifestEntry>.unmodifiable(models),
      defaultId: decoded['default'] is String ? decoded['default']! as String : null,
      schemaVersion: schemaVersion,
    );
  }

  /// 校验模型文件存在且 sha256 与清单一致；返回模型文件的绝对路径。
  static Future<String> verifyModel(
    String modelsDir,
    ModelManifestEntry entry,
  ) async {
    final File file = File(p.join(modelsDir, entry.file));
    if (!await file.exists()) {
      throw AppException(AppError.modelMissing, '模型文件不存在：${file.path}');
    }
    final String actual;
    try {
      actual = await _sha256OfFile(file);
    } on FileSystemException catch (error) {
      throw AppException(AppError.ioFailure, error.message);
    }
    if (actual != entry.sha256) {
      throw AppException(
        AppError.modelCorrupted,
        'sha256 不匹配：期望 ${entry.sha256}，实际 $actual',
      );
    }
    return file.path;
  }

  static Future<String> _sha256OfFile(File file) async {
    final Digest digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }
}
