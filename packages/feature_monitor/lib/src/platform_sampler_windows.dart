import 'dart:async';

import 'package:core_contract/core_contract.dart';
import 'package:flutter/services.dart';

/// 可轮询的平台采集器（Windows 首期实现）。
abstract interface class PollingPlatformSampler implements PlatformSampler {
  /// 主动拉一次 CPU / 内存；失败时保留上一次的值。
  Future<void> poll();

  /// 读取设备环境；失败时返回空 map。
  Future<Map<String, Object?>> readEnvironment();

  /// 进程入口至今的毫秒数；拿不到时为 null。
  Future<double?> readUptimeMs();

  /// 是否成功连上原生采集器（面板据此提示"该平台未实现"）。
  bool get available;

  /// 最近一次失败原因（可读）。
  String? get lastError;
}

/// Windows 采集器：走 `f_clinet/diagnostics` MethodChannel。
///
/// 换平台时只新增一个实现（P8/P9 的 `/proc`、`task_info`），
/// Dart 接口与面板不动。
class WindowsPlatformSampler implements PollingPlatformSampler {
  WindowsPlatformSampler({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('f_clinet/diagnostics');

  final MethodChannel _channel;

  ProcessUsage _usage = ProcessUsage.zero;
  Map<String, Object?> _environment = const <String, Object?>{};
  bool _available = false;
  String? _lastError;

  @override
  bool get available => _available;

  @override
  String? get lastError => _lastError;

  @override
  ProcessUsage readUsage() => _usage;

  @override
  Future<double?> readUptimeMs() async {
    try {
      final num? value = await _channel.invokeMethod<num>('uptime');
      return value?.toDouble();
    } on MissingPluginException {
      _lastError = '当前平台未实现诊断采集器';
      return null;
    } on PlatformException catch (error) {
      _lastError = error.message ?? error.code;
      return null;
    }
  }

  @override
  Future<void> poll() async {
    try {
      final Map<String, Object?>? map =
          await _channel.invokeMapMethod<String, Object?>('usage');
      if (map == null) {
        return;
      }
      _usage = ProcessUsage(
        cpuPercent: (map['cpu_percent'] as num?)?.toDouble() ?? 0,
        workingSetMb: (map['working_set_mb'] as num?)?.toDouble() ?? 0,
        privateBytesMb: (map['private_mb'] as num?)?.toDouble() ?? 0,
      );
      _available = true;
      _lastError = null;
    } on MissingPluginException {
      _lastError = '当前平台未实现诊断采集器';
    } on PlatformException catch (error) {
      _lastError = error.message ?? error.code;
    }
  }

  @override
  Future<Map<String, Object?>> readEnvironment() async {
    try {
      final Map<String, Object?>? map =
          await _channel.invokeMapMethod<String, Object?>('environment');
      if (map != null) {
        _environment = Map<String, Object?>.unmodifiable(map);
        _available = true;
      }
    } on MissingPluginException {
      _lastError = '当前平台未实现诊断采集器';
    } on PlatformException catch (error) {
      _lastError = error.message ?? error.code;
    }
    return _environment;
  }

  @override
  Future<StartupMarks> readStartup() async {
    return StartupMarks(processToFirstFrameMs: await readUptimeMs());
  }
}
