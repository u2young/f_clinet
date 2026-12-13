import 'dart:io';

import 'app_paths.dart';

/// 日志级别，数值越大越严重。
enum AppLogLevel {
  trace(0),
  debug(1),
  info(2),
  warn(3),
  error(4);

  const AppLogLevel(this.severity);

  final int severity;
}

/// 分级日志：同时输出到控制台与文件（`<root>/logs/app.log`）。
///
/// 启动期由 `main()` 调用 [init] 完成初始化；其余代码用
/// [AppLogger.current] 判空后写日志，避免因为日志未初始化而崩溃。
class AppLogger {
  AppLogger._(this._file, this._minLevel, this._echoToConsole);

  static AppLogger? _created;

  /// 已初始化的实例；未初始化时为 null。
  static AppLogger? get current => _created;

  /// 已初始化的实例；未初始化时抛异常（仅用于确定已初始化过的场景）。
  static AppLogger get instance {
    final AppLogger? logger = _created;
    if (logger == null) {
      throw StateError('AppLogger 尚未初始化，请先调用 AppLogger.init()');
    }
    return logger;
  }

  /// 初始化日志，写入 `<paths.logsDir>/app.log`。
  static Future<AppLogger> init({
    required AppPaths paths,
    AppLogLevel minLevel = AppLogLevel.info,
    bool echoToConsole = true,
  }) async {
    await paths.ensureDirectories();
    final AppLogger logger = AppLogger._(
      File(paths.logFile),
      minLevel,
      echoToConsole,
    );
    _created = logger;
    return logger;
  }

  /// 关闭日志：等待已排队的写入落盘。
  static Future<void> shutdown() async {
    final AppLogger? logger = _created;
    _created = null;
    await logger?._flush();
  }

  final File _file;
  final AppLogLevel _minLevel;
  final bool _echoToConsole;

  /// 串行化写入，避免并发 append 交错。
  Future<void> _pending = Future<void>.value();

  void trace(String message, {String? tag}) =>
      _log(AppLogLevel.trace, message, tag: tag);

  void debug(String message, {String? tag}) =>
      _log(AppLogLevel.debug, message, tag: tag);

  void info(String message, {String? tag}) =>
      _log(AppLogLevel.info, message, tag: tag);

  void warn(String message, {String? tag, Object? error, StackTrace? stackTrace}) =>
      _log(AppLogLevel.warn, message, tag: tag, error: error, stackTrace: stackTrace);

  void error(String message, {String? tag, Object? error, StackTrace? stackTrace}) =>
      _log(AppLogLevel.error, message, tag: tag, error: error, stackTrace: stackTrace);

  void _log(
    AppLogLevel level,
    String message, {
    String? tag,
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (level.severity < _minLevel.severity) {
      return;
    }
    final String line = _format(level, message, tag: tag);
    if (_echoToConsole) {
      stdout.writeln(line);
    }
    _pending = _pending.then((_) => _append(line, error, stackTrace));
  }

  Future<void> _append(String line, Object? error, StackTrace? stackTrace) async {
    final StringBuffer buffer = StringBuffer(line)..writeln();
    if (error != null) {
      buffer.writeln('    原因: $error');
    }
    if (stackTrace != null) {
      buffer.writeln(stackTrace);
    }
    try {
      await _file.writeAsString(buffer.toString(), mode: FileMode.append, flush: false);
    } on FileSystemException {
      // 日志写失败不能影响业务：此时已经写到控制台，直接放弃文件写入。
    }
  }

  String _format(AppLogLevel level, String message, {String? tag}) {
    final String timestamp = DateTime.now().toIso8601String();
    final String levelName = level.name.toUpperCase().padRight(5);
    final String tagPart = tag == null ? '' : '[$tag] ';
    // 多行消息缩进，保证日志文件按行可解析。
    final String normalized = message.replaceAll('\r\n', '\n').split('\n').join('\n    ');
    return '$timestamp $levelName $tagPart$normalized';
  }

  Future<void> _flush() => _pending;
}
