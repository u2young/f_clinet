/// 契约层对外入口。
///
/// 规则：本包只放抽象与纯数据（接口、DTO、事件基类、错误码、路由声明），
/// 不放任何实现、不放任何第三方 SDK、不依赖其他内部包。
library;

export 'src/app_error.dart';
export 'src/app_event.dart';
export 'src/app_module.dart';
export 'src/diagnostics.dart';
export 'src/llm_service.dart';
export 'src/model_catalog.dart';
export 'src/route_spec.dart';
export 'src/service_registry.dart';
