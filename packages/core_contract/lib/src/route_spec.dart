import 'package:flutter/widgets.dart';

/// 一条路由声明：路径 + 页面构建器。
@immutable
class RouteSpec {
  const RouteSpec({
    required this.path,
    required this.builder,
    this.isHome = false,
  });

  /// 绝对路径，必须以模块 id 作为前缀（如 `/chat`）。
  final String path;

  /// 页面构建器。
  final WidgetBuilder builder;

  /// 是否作为默认首页候选；多个候选时取 order 最小的模块。
  final bool isHome;
}
