import 'dart:io';

/// 用当前平台分隔符拼接路径片段。
String joinPath(String left, String right) {
  final String separator = Platform.pathSeparator;
  if (left.isEmpty) {
    return right;
  }
  if (left.endsWith(separator)) {
    return '$left$right';
  }
  return '$left$separator$right';
}

/// 应用级路径解析：日志、配置、模型目录。
///
/// Windows 落在 `%LOCALAPPDATA%\<appName>`，macOS 落在
/// `~/Library/Application Support/<appName>`，Linux 落在 `$XDG_DATA_HOME/<appName>`。
class AppPaths {
  AppPaths({required this.appName, String? rootDir}) : _rootOverride = rootDir;

  /// 用默认根目录创建（绝大多数场景用这个）。
  factory AppPaths.forApp(String appName) => AppPaths(appName: appName);

  /// 应用标识，同时作为数据目录名。
  final String appName;

  final String? _rootOverride;

  /// 应用数据根目录。
  String get rootDir => _rootOverride ?? _defaultRootDir();

  /// 日志目录。
  String get logsDir => joinPath(rootDir, 'logs');

  /// 日志文件。
  String get logFile => joinPath(logsDir, 'app.log');

  /// 模型目录（不随应用分发时，由用户/安装包放入）。
  String get modelsDir => joinPath(rootDir, 'models');

  /// 配置文件。
  String get configFile => joinPath(rootDir, 'config.json');

  /// 创建根目录与日志目录（幂等）。
  Future<void> ensureDirectories() async {
    await Directory(rootDir).create(recursive: true);
    await Directory(logsDir).create(recursive: true);
  }

  String _defaultRootDir() {
    final Map<String, String> env = Platform.environment;
    if (Platform.isWindows) {
      final String? localAppData = env['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        return joinPath(localAppData, appName);
      }
    } else if (Platform.isMacOS) {
      final String? home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        return joinPath(joinPath(joinPath(home, 'Library'), 'Application Support'), appName);
      }
    } else {
      final String? xdgDataHome = env['XDG_DATA_HOME'];
      if (xdgDataHome != null && xdgDataHome.isNotEmpty) {
        return joinPath(xdgDataHome, appName);
      }
      final String? home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        return joinPath(joinPath(home, '.local'), joinPath('share', appName));
      }
    }
    return joinPath(Directory.systemTemp.path, appName);
  }
}
