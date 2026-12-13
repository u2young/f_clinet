import 'package:core_contract/core_contract.dart';
import 'package:flutter/widgets.dart';

/// 服务容器的跨页面访问入口。
///
/// 页面由路由构建器创建，拿不到构造函数参数，因此由壳在根部注入容器；
/// 页面用 [AppScope.of] 取容器，再用 `findOrNull<T>()` 可选降级。
class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.registry,
    required super.child,
  });

  /// 当前应用的服务容器。
  final ServiceRegistry registry;

  /// 取容器；不在壳内使用会抛 [StateError]。
  static ServiceRegistry of(BuildContext context) {
    final AppScope? scope =
        context.dependOnInheritedWidgetOfExactType<AppScope>();
    if (scope == null) {
      throw StateError('AppScope 未找到：请确认页面由 AppBootstrap 渲染');
    }
    return scope.registry;
  }

  /// 取容器；不在壳内时返回 null（便于组件单测直接渲染）。
  static ServiceRegistry? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<AppScope>()?.registry;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) => oldWidget.registry != registry;
}
