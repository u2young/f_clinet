import 'package:core_platform/core_platform.dart';
import 'package:flutter/widgets.dart';

import 'app_bootstrap.dart';
import 'composition_root.dart';

/// 应用入口：只做初始化（日志/路径）与启动，不含业务逻辑。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final AppPaths paths = AppPaths.forApp('f_clinet');
  await paths.ensureDirectories();
  final AppLogger logger = await AppLogger.init(paths: paths);
  logger.info('启动完成，数据目录：${paths.rootDir}', tag: 'main');

  runApp(const AppBootstrap(modules: kModules));
}
