import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'degrade_policy.dart';
import 'diagnostics_store.dart';
import 'metrics_aggregator.dart';
import 'platform_sampler_windows.dart';

/// 诊断服务：把各来源的数据收进环形缓冲，批量落盘，并给面板提供快照。
///
/// 所有方法都是"内存写 + 定时批量落盘"，面板与业务线程不会被磁盘 I/O 阻塞。
/// 预算口径见 `docs/开发计划…` §P7.5；超标时由 [DegradePolicy] 自动降频。
class DiagnosticsService implements DiagnosticsSink, Disposable {
  DiagnosticsService({
    required this.directory,
    PlatformSampler? sampler,
    AppConfigStore? config,
    DateTime Function()? clock,
    this.appVersion =
        const String.fromEnvironment('APP_VERSION', defaultValue: 'dev'),
    Duration sampleInterval = const Duration(seconds: 1),
  })  : _sampler = sampler ?? WindowsPlatformSampler(),
        _config = config,
        _clock = clock ?? DateTime.now,
        _sampleInterval = sampleInterval {
    _store = DiagnosticsStore(directory: directory, clock: _clock);
  }

  /// 落盘目录：`<AppPaths.rootDir>/diagnostics`。
  final Directory directory;

  /// 应用版本（构建期由 `--dart-define=APP_VERSION` 注入）。
  final String appVersion;

  final PlatformSampler _sampler;
  final AppConfigStore? _config;
  final DateTime Function() _clock;
  late final DiagnosticsStore _store;
  final DegradePolicy _policy = DegradePolicy();

  final Stopwatch _session = Stopwatch();

  final List<StartupRecord> _startups = <StartupRecord>[];
  final List<SamplePoint> _cpu = <SamplePoint>[];
  final List<SamplePoint> _memory = <SamplePoint>[];
  final List<double> _frameWindow = <double>[];
  final List<InferenceRecord> _inference = <InferenceRecord>[];
  final List<ErrorGroup> _errors = <ErrorGroup>[];

  FrameStats _latestFrames = FrameStats.empty;
  Map<String, Object?> _environment = const <String, Object?>{};
  ProcessUsage _lastUsage = ProcessUsage.zero;

  double? _bootstrapUptimeMs;
  double? _modelReadyMs;
  Duration _sampleInterval;
  Timer? _sampleTimer;
  Timer? _frameTimer;

  FlutterExceptionHandler? _previousFlutterError;  bool Function(Object, StackTrace)? _previousPlatformError;
  AppLifecycleListener? _lifecycle;

  bool _enabled = true;
  bool _started = false;
  bool _disposed = false;

  /// 是否启用采集（配置项 `diagnostics.enabled`，默认开启）。
  bool get enabled => _enabled;

  /// 采集器是否可用（非 Windows / 未实现时为 false）。
  bool get samplerAvailable {
    final PlatformSampler sampler = _sampler;
    return sampler is PollingPlatformSampler && sampler.available;
  }

  /// 采集器最近一次失败原因。
  String? get samplerError {
    final PlatformSampler sampler = _sampler;
    return sampler is PollingPlatformSampler ? sampler.lastError : null;
  }

  /// 启动采集：读配置、读环境、挂帧回调与错误钩子、开始 1 Hz 采样。
  Future<void> start() async {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    _session.start();
    final AppConfigStore? config = _config;
    if (config != null) {
      final bool? flag = await config.get<bool>('diagnostics.enabled');
      if (flag == false) {
        _enabled = false;
        return;
      }
    }
    _environment = await _readEnvironment();
    _bootstrapUptimeMs = await _readUptime();
    _hookErrors();
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
    _frameTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _flushFrames();
    });
    _startSampling();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_recordColdStartup());
    });
  }

  // ---------------------------------------------------------------- 采样

  void _startSampling() {
    _sampleTimer?.cancel();
    _sampleTimer = Timer.periodic(_sampleInterval, (_) {
      unawaited(_sampleOnce());
    });
  }

  Future<void> _sampleOnce() async {
    if (_disposed) {
      return;
    }
    final Stopwatch stopwatch = Stopwatch()..start();
    final PlatformSampler sampler = _sampler;
    if (sampler is PollingPlatformSampler) {
      try {
        await sampler.poll();
      } on Object {
        // 采集失败保留上一次的值，不影响业务。
      }
    }
    stopwatch.stop();
    final double costMs = stopwatch.elapsedMicroseconds / 1000.0;
    final ProcessUsage usage = sampler.readUsage();
    _lastUsage = usage;
    sample(SampleKind.cpuPercent, usage.cpuPercent);
    sample(SampleKind.workingSetMb, usage.workingSetMb);
    if (_policy.record(costMs)) {
      _sampleInterval = const Duration(seconds: 5);
      _startSampling();
      _store.append('runtime', <String, Object?>{
        'schema_version': kDiagnosticsSchemaVersion,
        'ts': _clock().toIso8601String(),
        'kind': 'degraded',
        'reason': _policy.reason,
      });
    }
  }

  @override
  void sample(SampleKind kind, double value) {
    if (!_enabled || _disposed) {
      return;
    }
    final DateTime now = _clock();
    switch (kind) {
      case SampleKind.cpuPercent:
        _cpu.add(SamplePoint(at: now, value: value));
        _trimPoints(_cpu);
        _store.append('runtime', SamplePoint(at: now, value: value).toJson(kind));
        break;
      case SampleKind.workingSetMb:
        _memory.add(SamplePoint(at: now, value: value));
        _trimPoints(_memory);
        _store.append('runtime', SamplePoint(at: now, value: value).toJson(kind));
        break;
      case SampleKind.privateBytesMb:
        _store.append('runtime', SamplePoint(at: now, value: value).toJson(kind));
        break;
      case SampleKind.frameTimeMs:
        _frameWindow.add(value);
        break;
    }
  }

  void _trimPoints(List<SamplePoint> points) {
    const int maxPoints = 20000;
    if (points.length > maxPoints) {
      points.removeRange(0, points.length - maxPoints);
    }
  }

  // ---------------------------------------------------------------- 帧

  void _onTimings(List<FrameTiming> timings) {
    if (!_enabled || _disposed) {
      return;
    }
    for (final FrameTiming timing in timings) {
      final double ms =
          (timing.buildDuration + timing.rasterDuration).inMicroseconds / 1000.0;
      _frameWindow.add(ms);
    }
    if (_frameWindow.length > 20000) {
      _frameWindow.removeRange(0, _frameWindow.length - 20000);
    }
  }

  void _flushFrames() {
    if (_frameWindow.isEmpty || _disposed) {
      return;
    }
    _latestFrames = aggregateFrames(_frameWindow);
    _store.append('runtime', _latestFrames.toJson(_clock()));
    _frameWindow.clear();
  }

  // ---------------------------------------------------------------- 打点

  @override
  void mark(String stage, {Map<String, Object?>? attrs}) {
    if (!_enabled || _disposed) {
      return;
    }
    final DateTime now = _clock();
    switch (stage) {
      case 'model_ready':
        final Object? modelId = attrs?['model_id'];
        final Object? quantization = attrs?['quantization'];
        _environment = <String, Object?>{
          ..._environment,
          if (modelId is String) 'model_id': modelId,
          if (quantization is String) 'model_quantization': quantization,
        };
        _modelReadyMs = _processNowMs();
        if (_startups.isNotEmpty && !_startups.last.marks.isWarm) {
          _startups[_startups.length - 1] = StartupRecord(
            at: _startups.last.at,
            marks: _startups.last.marks.copyWith(
              processToModelReadyMs: _modelReadyMs,
            ),
          );
        }
        _store.append('startup', <String, Object?>{
          'schema_version': kDiagnosticsSchemaVersion,
          'ts': now.toIso8601String(),
          'stage': 'model_ready',
          'uptime_ms': _modelReadyMs,
          ...?attrs,
        });
        break;
      case 'inference':
        final InferenceRecord record = InferenceRecord(
          at: now,
          modelId: attrs?['model_id'] as String? ?? 'unknown',
          tokenCount: (attrs?['token_count'] as num?)?.toInt() ?? 0,
          tokensPerSecond:
              (attrs?['tokens_per_second'] as num?)?.toDouble() ?? 0,
          firstTokenMs: (attrs?['first_token_ms'] as num?)?.toDouble(),
          loadMs: (attrs?['load_ms'] as num?)?.toDouble(),
        );
        _inference.add(record);
        if (_inference.length > 50) {
          _inference.removeAt(0);
        }
        _store.append('inference', record.toJson());
        break;
      case 'model_load':
        _store.append('runtime', <String, Object?>{
          'schema_version': kDiagnosticsSchemaVersion,
          'ts': now.toIso8601String(),
          'stage': 'model_load',
          ...?attrs,
        });
        break;
      default:
        _store.append('events', <String, Object?>{
          'schema_version': kDiagnosticsSchemaVersion,
          'ts': now.toIso8601String(),
          'stage': stage,
          ...?attrs,
        });
        break;
    }
  }

  // ---------------------------------------------------------------- 错误

  @override
  void error(Object error, StackTrace? st, {String? code}) {
    if (!_enabled || _disposed) {
      return;
    }
    final String message =
        error is AppException ? error.error.message : '$error';
    final String? errorCode =
        code ?? (error is AppException ? error.error.code : null);
    final String signature = '${errorCode ?? 'error'}|${message.split('\n').first}';
    final DateTime now = _clock();
    final int index =
        _errors.lastIndexWhere((ErrorGroup group) => group.signature == signature);
    final ErrorGroup group;
    if (index >= 0 &&
        now.difference(_errors[index].lastAt) <= const Duration(seconds: 60)) {
      group = _errors[index].incremented(now);
      _errors[index] = group;
    } else {
      group = ErrorGroup(
        signature: signature,
        message: message,
        count: 1,
        firstAt: now,
        lastAt: now,
        code: errorCode,
        stack: _truncate(st?.toString()),
      );
      _errors.add(group);
      if (_errors.length > 100) {
        _errors.removeAt(0);
      }
    }
    _store.append('errors', <String, Object?>{
      'schema_version': kDiagnosticsSchemaVersion,
      'ts': now.toIso8601String(),
      'code': errorCode,
      'message': message,
      'count': group.count,
      'stack': _truncate(st?.toString()),
    });
  }

  void _hookErrors() {
    _previousFlutterError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      error(details.exception, details.stack, code: 'flutter');
      _previousFlutterError?.call(details);
    };
    _previousPlatformError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (Object exception, StackTrace stack) {
      error(exception, stack, code: 'platform');
      final bool Function(Object, StackTrace)? previous = _previousPlatformError;
      return previous == null ? false : previous(exception, stack);
    };
  }

  // ---------------------------------------------------------------- 启动

  Future<void> _recordColdStartup() async {
    final double? firstFrame = await _readUptime();
    final double bootstrap = _bootstrapUptimeMs ?? 0;
    final double? segment = firstFrame == null
        ? null
        : (firstFrame - bootstrap < 0 ? 0 : firstFrame - bootstrap);
    _addStartup(StartupRecord(
      at: _clock(),
      marks: StartupMarks(
        processToDartMainMs: bootstrap,
        dartMainToFrameMs: segment,
        processToFirstFrameMs: firstFrame,
        processToModelReadyMs: _modelReadyMs,
      ),
    ));
  }

  void _addStartup(StartupRecord record) {
    _startups.add(record);
    if (_startups.length > 20) {
      _startups.removeAt(0);
    }
    _store.append('startup', record.toJson());
  }

  void _onResume() {
    if (!_enabled || _disposed) {
      return;
    }
    final Stopwatch warm = Stopwatch()..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      warm.stop();
      _addStartup(StartupRecord(
        at: _clock(),
        marks: StartupMarks(
          dartMainToFrameMs: warm.elapsedMicroseconds / 1000.0,
          processToFirstFrameMs: warm.elapsedMicroseconds / 1000.0,
          isWarm: true,
        ),
      ));
    });
  }

  // ---------------------------------------------------------------- 快照

  @override
  MetricsSnapshot snapshot() {
    final List<ErrorGroup> errors = List<ErrorGroup>.of(_errors)
      ..sort((ErrorGroup a, ErrorGroup b) => b.count.compareTo(a.count));
    return MetricsSnapshot(
      generatedAt: _clock(),
      startups: List<StartupRecord>.unmodifiable(_startups),
      cpuSeries: List<SamplePoint>.unmodifiable(_tail(_cpu)),
      memorySeries: List<SamplePoint>.unmodifiable(_tail(_memory)),
      frames: _latestFrames,
      inference: List<InferenceRecord>.unmodifiable(_inference),
      errors: List<ErrorGroup>.unmodifiable(errors),
      environment: Map<String, Object?>.unmodifiable(_environment),
      overhead: OverheadStats(
        sampleCostP95Ms: _policy.p95Ms,
        rssMb: _lastUsage.workingSetMb,
        diskBytesWritten: _store.bytesWritten,
        degraded: _policy.degraded,
        degradeReason: _policy.reason,
      ),
    );
  }

  /// 面板只看近 5 分钟（1 Hz 采样时 300 点）。
  List<SamplePoint> _tail(List<SamplePoint> points) {
    const int maxPoints = 300;
    if (points.length <= maxPoints) {
      return List<SamplePoint>.of(points);
    }
    return points.sublist(points.length - maxPoints);
  }

  // ---------------------------------------------------------------- 导出

  /// 立即把缓冲落盘（退出前与测试使用）。
  Future<void> flush() => _store.flush();

  /// 导出诊断包（近 3 天 JSONL + 环境 + 最近日志），内容已脱敏。
  Future<String> exportBundle({
    Duration within = const Duration(days: 3),
  }) async {
    final Archive archive = Archive();
    final List<File> files = await _store.recentFiles(within: within);
    for (final File file in files) {
      final String text =
          _redact(utf8.decode(await file.readAsBytes(), allowMalformed: true));
      final List<int> bytes = utf8.encode(text);
      archive.addFile(ArchiveFile(p.basename(file.path), bytes.length, bytes));
    }

    final StringBuffer readme = StringBuffer()
      ..writeln('f_clinet 诊断包')
      ..writeln('生成时间：${_clock().toIso8601String()}')
      ..writeln('应用版本：$appVersion')
      ..writeln('包含：近 ${within.inDays} 天 JSONL 采集数据、环境信息、最近日志')
      ..writeln('脱敏：用户目录、临时目录、诊断目录已替换为占位符')
      ..writeln('说明：完全离线生成，未上传任何服务器。');
    final List<int> readmeBytes = utf8.encode(readme.toString());
    archive.addFile(
      ArchiveFile('README.txt', readmeBytes.length, readmeBytes),
    );

    final String envText = const JsonEncoder.withIndent(' ').convert(
      <String, Object?>{
        ..._environment,
        'app_version': appVersion,
        'schema_version': kDiagnosticsSchemaVersion,
      },
    );
    final List<int> envBytes = utf8.encode(_redact(envText));
    archive.addFile(ArchiveFile('environment.json', envBytes.length, envBytes));

    final File logFile = File(p.join(p.dirname(directory.path), 'logs', 'app.log'));
    if (await logFile.exists()) {
      final int length = await logFile.length();
      final RandomAccessFile reader = await logFile.open();
      try {
        const int maxTail = 64 * 1024;
        final int start = length > maxTail ? length - maxTail : 0;
        await reader.setPosition(start);
        final List<int> tail = await reader.read(length - start);
        final List<int> logBytes = utf8.encode(
          _redact(utf8.decode(tail, allowMalformed: true)),
        );
        archive.addFile(ArchiveFile('app.log.tail', logBytes.length, logBytes));
      } finally {
        await reader.close();
      }
    }

    final List<int>? encoded = ZipEncoder().encode(archive);
    if (encoded == null) {
      throw StateError('诊断包压缩失败');
    }
    final File output = File(p.join(
      directory.path,
      'diagnostics-${_clock().millisecondsSinceEpoch}.zip',
    ));
    await output.parent.create(recursive: true);
    await output.writeAsBytes(encoded, flush: true);
    return output.path;
  }

  String _redact(String text) {
    String out = text;
    // JSONL 里的路径是转义过的（`C:\\Users\\...`），原始串与转义串都要替换。
    void scrub(String value, String placeholder) {
      if (value.isEmpty) {
        return;
      }
      out = out.replaceAll(value, placeholder);
      final String escaped = jsonEncode(value).replaceAll('"', '');
      if (escaped != value) {
        out = out.replaceAll(escaped, placeholder);
      }
    }

    scrub(directory.path, '<diagnostics>');
    scrub(p.dirname(directory.path), '<appdata>');
    scrub(Directory.systemTemp.path, '<temp>');
    final String? profile = Platform.environment['USERPROFILE'];
    if (profile != null && profile.isNotEmpty) {
      scrub(profile, '<user>');
    }
    // 兜底：任何盘的 Users\<名字> 前缀（含转义反斜杠）。
    out = out.replaceAll(
      RegExp(r'[A-Za-z]:\\{1,4}Users\\{1,4}[^\\\s"<>]+'),
      '<user>',
    );
    return out;
  }

  String? _truncate(String? value) {
    if (value == null) {
      return null;
    }
    const int maxChars = 4000;
    return value.length <= maxChars ? value : value.substring(0, maxChars);
  }

  // ---------------------------------------------------------------- 其它

  Future<Map<String, Object?>> _readEnvironment() async {
    final PlatformSampler sampler = _sampler;
    Map<String, Object?> env = const <String, Object?>{};
    if (sampler is PollingPlatformSampler) {
      env = await sampler.readEnvironment();
    }
    final Map<String, Object?> result = <String, Object?>{
      'schema_version': kDiagnosticsSchemaVersion,
      'ts': _clock().toIso8601String(),
      'os': env['os'] ?? Platform.operatingSystem,
      'os_version': Platform.operatingSystemVersion,
      'os_build': env['os_build'],
      'cpu': env['cpu'],
      'cores': env['cores'] ?? Platform.numberOfProcessors,
      'ram_mb': env['ram_mb'],
      'screen': env['screen'],
      'executable': Platform.resolvedExecutable,
      'app_version': appVersion,
    };
    _store.append('env', result);
    return Map<String, Object?>.unmodifiable(result);
  }

  Future<double?> _readUptime() async {
    final PlatformSampler sampler = _sampler;
    if (sampler is PollingPlatformSampler) {
      return sampler.readUptimeMs();
    }
    return null;
  }

  double _processNowMs() =>
      (_bootstrapUptimeMs ?? 0) + _session.elapsedMilliseconds;

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _sampleTimer?.cancel();
    _frameTimer?.cancel();
    if (_started) {
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      FlutterError.onError = _previousFlutterError;
      PlatformDispatcher.instance.onError = _previousPlatformError;
    }
    _lifecycle?.dispose();
    unawaited(_store.close());
  }
}
