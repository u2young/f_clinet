/// 平台无关基础设施对外入口。
///
/// 本包只用 `dart:io`，不依赖 Flutter，因此工具脚本与单测可直接使用。
library;

export 'src/app_config.dart';
export 'src/app_event_bus.dart';
export 'src/app_logger.dart';
export 'src/app_paths.dart';
