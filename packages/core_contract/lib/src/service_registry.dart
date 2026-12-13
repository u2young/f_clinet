/// 最小服务容器：以类型为 key 持有单例，取不到时可降级。
///
/// 只做"注册 / 按类型取用"，不做扫描、不做反射 —— 这也是"删除模块不留残链"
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
  void dispose() => _services.clear();
}
