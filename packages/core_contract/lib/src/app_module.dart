import 'package:flutter/widgets.dart';

import 'route_spec.dart';
import 'service_registry.dart';

/// 导航挂载位置。
enum NavPlacement {
  /// 不进入主导航（纯后台能力模块）。
  none,

  /// 进入左侧主导航。
  rail,

  /// 归入设置页入口。
  settingsEntry,
}

/// 一个可插拔功能模块的全部契约信息。
///
/// 硬约束：
/// * 模块之间禁止互相 import，也不允许互为 pubspec 依赖；
/// * 需要别的模块提供的能力时，只能从 [ServiceRegistry.findOrNull] 取接口，
///   取不到就降级渲染，绝不因提供方被删除而编译失败；
/// * 模块只能在 `apps/shell/lib/composition_root.dart` 被引用。
abstract interface class AppModule {
  /// 稳定标识，用于日志与导航 key，全仓唯一。
  String get id;

  /// 导航栏文案。
  String get title;

  /// 导航栏图标。
  IconData get icon;

  /// 导航排序，值越小越靠前。
  int get order;

  /// 挂载位置。
  NavPlacement get nav;

  /// 本模块贡献的页面。路径必须带模块前缀（如 `/chat`），避免互相冲突。
  List<RouteSpec> get routes;

  /// 向容器注册本模块提供的能力。启动装配期调用一次。
  void register(ServiceRegistry registry);
}
