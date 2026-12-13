/// 可释放资源：注册进 [ServiceRegistry] 后，容器释放时统一调用。
///
/// 实现必须幂等：容器不保证只调用一次（例如热重启与进程退出各一次）。
abstract interface class Disposable {
  /// 释放持有的资源。
  void dispose();
}

/// 最小服务容器：以类型为 key 持有单例，取不到时可降级。
///
/// 只做"注册 / 按类型取用 / 释放"，不做扫描、不做反射 —— 这也是"删除模块不留残链"
/// 的基础：调用方拿到 null 就渲染降级视图，而不是编译失败。
class ServiceRegistry {
  final Map<Type, Object> _services = <Type, Object>{};

  /// 已注册服务数量（用于单测断言与启动日志）。
  int get length => _services.length;

  /// 是否已注册 [T]。
  bool contains<T extends Object>() => _services.containsKey(T);

  /// 注册 [T] 的实现。
  ///
  /// 默认重复注册即报错，避免装配期悄悄被覆盖；确需替换时显式传 `replace: true`。
  void register<T extends Object>(T service, {bool replace = false}) {
    if (!replace && _services.containsKey(T)) {
      throw StateError('服务 $T 已被注册，如需覆盖请显式传 replace: true');
    }
    _services[T] = service;
  }

  /// 按类型取服务；未注册时抛 [StateError]。
  T find<T extends Object>() {
    final Object? service = _services[T];
    if (service is T) {
      return service;
    }
    throw StateError('服务 $T 未注册');
  }

  /// 按类型取服务；未注册时返回 null（调用方据此降级）。
  T? findOrNull<T extends Object>() {
    final Object? service = _services[T];
    return service is T ? service : null;
  }

  /// 注销 [T]，返回是否真的删除了。
  bool unregister<T extends Object>() => _services.remove(T) != null;

  /// 释放全部服务（应用退出或热重启时调用）。
  ///
  /// 先清空映射再逐个释放，保证即使某个服务释放失败，容器也不会残留
  /// 半释放状态；实现了 [Disposable] 的服务会被通知释放，其余仅解除引用。
  void dispose() {
    final List<Object> services = _services.values.toList(growable: false);
    _services.clear();
    for (final Object service in services) {
      if (service is Disposable) {
        service.dispose();
      }
    }
  }
}
