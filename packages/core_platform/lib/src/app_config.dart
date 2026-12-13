import 'dart:convert';
import 'dart:io';

/// 基于 JSON 文件的键值配置存储。
///
/// 只负责"读一次、改、写回"，不做类型转换之外的业务校验。
class AppConfigStore {
  AppConfigStore(this._file);

  final File _file;
  final Map<String, Object?> _values = <String, Object?>{};

  bool _loaded = false;

  /// 读取配置（幂等，只读磁盘一次）。
  Future<Map<String, Object?>> load() async {
    if (_loaded) {
      return _values;
    }
    _loaded = true;
    if (!await _file.exists()) {
      return _values;
    }
    final String raw = await _file.readAsString();
    if (raw.trim().isEmpty) {
      return _values;
    }
    final Object? decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      _values.addAll(decoded);
    }
    return _values;
  }

  /// 读取一个值；类型不符时返回 null。
  Future<T?> get<T>(String key) async {
    await load();
    final Object? value = _values[key];
    return value is T ? value : null;
  }

  /// 写入一个值并立即落盘。
  Future<void> set(String key, Object? value) async {
    await load();
    _values[key] = value;
    await _flush();
  }

  /// 删除一个值并立即落盘。
  Future<void> remove(String key) async {
    await load();
    if (_values.remove(key) != null) {
      await _flush();
    }
  }

  /// 当前全部配置（只读快照）。
  Future<Map<String, Object?>> snapshot() async {
    await load();
    return Map<String, Object?>.unmodifiable(_values);
  }

  Future<void> _flush() async {
    await _file.parent.create(recursive: true);
    const JsonEncoder encoder = JsonEncoder.withIndent('  ');
    await _file.writeAsString(encoder.convert(_values));
  }
}
