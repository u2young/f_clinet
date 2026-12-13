import 'package:core_contract/core_contract.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// 一条导航项：进入主导航的模块 + 该模块的导航落点路由。
@immutable
class AppNavEntry {
  const AppNavEntry({required this.module, required this.route});

  /// 模块。
  final AppModule module;

  /// 点击导航项时跳转的路由（`isHome` 优先，否则取第一条）。
  final RouteSpec route;
}

/// 路由聚合器：把装配清单里的模块路由拼成一张 go_router 路由表。
///
/// 职责边界：
/// * 只认识 [AppModule] / [RouteSpec]，不认识任何具体模块；
/// * 启动时校验路由表（路径唯一、路径带模块前缀、入口模块必须有路由），
///   冲突直接抛 [StateError]，让装配错误在启动期暴露而不是运行期 404；
/// * 未匹配路径统一渲染 [AppNotFoundPage]。
class AppRouter {
  AppRouter({required List<AppModule> modules})
      : modules = List<AppModule>.unmodifiable(
          <AppModule>[...modules]
            ..sort((AppModule a, AppModule b) => a.order.compareTo(b.order)),
        ) {
    _assertRoutes(this.modules);
    navEntries = List<AppNavEntry>.unmodifiable(_buildNavEntries(this.modules));
  }

  /// 按 order 排好序的模块清单（壳注册服务时复用同一顺序）。
  final List<AppModule> modules;

  /// 主导航项，按 order 排序。
  late final List<AppNavEntry> navEntries;

  /// 路由表；首次访问时构建（在 `initState` 里触发，从而启动期完成校验）。
  late final GoRouter router = _createRouter();

  /// 首页路径：优先取 `isHome` 的路由，否则取第一个导航项 / 第一条路由。
  String get initialLocation {
    for (final AppNavEntry entry in navEntries) {
      if (entry.route.isHome) {
        return entry.route.path;
      }
    }
    if (navEntries.isNotEmpty) {
      return navEntries.first.route.path;
    }
    for (final AppModule module in modules) {
      if (module.routes.isNotEmpty) {
        return module.routes.first.path;
      }
    }
    return '/';
  }

  /// 当前 location 对应的导航项下标；无匹配时返回 -1（导航栏不选中任何项）。
  ///
  /// 用前缀匹配而不是精确匹配，是为了让 `/chat/history` 这类子路由
  /// 仍然把「对话」标为选中。
  int indexForLocation(String location) {
    for (int i = 0; i < navEntries.length; i++) {
      for (final RouteSpec spec in navEntries[i].module.routes) {
        if (location == spec.path || location.startsWith('${spec.path}/')) {
          return i;
        }
      }
    }
    return -1;
  }

  /// 释放路由表持有的资源。
  void dispose() => router.dispose();

  GoRouter _createRouter() {
    final List<RouteBase> routes;
    if (modules.isEmpty) {
      // 删到零模块时仍要能启动：给一个说明页，而不是直接 404。
      routes = <RouteBase>[
        GoRoute(
          path: '/',
          builder: (BuildContext context, GoRouterState state) =>
              const Scaffold(body: Center(child: Text('没有已装配的功能模块'))),
        ),
      ];
    } else {
      routes = <RouteBase>[
        ShellRoute(
          builder: (BuildContext context, GoRouterState state, Widget child) {
            return AppScaffold(
              title: 'f_clinet',
              destinations: <AppNavDestination>[
                for (final AppNavEntry entry in navEntries)
                  AppNavDestination(
                    label: entry.module.title,
                    icon: entry.module.icon,
                  ),
              ],
              selectedIndex: indexForLocation(state.uri.path),
              onDestinationSelected: (int index) =>
                  GoRouter.of(context).go(navEntries[index].route.path),
              child: child,
            );
          },
          routes: <RouteBase>[
            for (final AppModule module in modules)
              for (final RouteSpec spec in module.routes)
                GoRoute(
                  path: spec.path,
                  builder: (BuildContext context, GoRouterState state) =>
                      spec.builder(context),
                ),
          ],
        ),
      ];
    }
    return GoRouter(
      initialLocation: initialLocation,
      routes: routes,
      errorBuilder: (BuildContext context, GoRouterState state) =>
          AppNotFoundPage(location: state.uri.toString()),
    );
  }

  List<AppNavEntry> _buildNavEntries(List<AppModule> modules) {
    return <AppNavEntry>[
      for (final AppModule module in modules)
        if (module.nav == NavPlacement.rail && module.routes.isNotEmpty)
          AppNavEntry(module: module, route: _navRouteOf(module)),
    ];
  }

  /// 模块的导航落点：优先 `isHome`，否则第一条。
  RouteSpec _navRouteOf(AppModule module) {
    for (final RouteSpec spec in module.routes) {
      if (spec.isHome) {
        return spec;
      }
    }
    return module.routes.first;
  }

  void _assertRoutes(List<AppModule> modules) {
    final Map<String, String> owners = <String, String>{};
    for (final AppModule module in modules) {
      final String id = module.id;
      if (id.isEmpty) {
        throw StateError('模块 ${module.runtimeType} 的 id 不能为空');
      }
      if (module.nav != NavPlacement.none && module.routes.isEmpty) {
        throw StateError('模块 $id 声明了导航位置 ${module.nav}，但没有任何路由');
      }
      for (final RouteSpec spec in module.routes) {
        final String path = spec.path;
        if (!path.startsWith('/')) {
          throw StateError('模块 $id 的路由 $path 必须以 / 开头');
        }
        if (path != '/$id' && !path.startsWith('/$id/')) {
          throw StateError('模块 $id 的路由 $path 必须以 /$id 为前缀');
        }
        final String? owner = owners[path];
        if (owner != null) {
          throw StateError('路由路径冲突：$path 同时被模块 $owner 与 $id 注册');
        }
        owners[path] = id;
      }
    }
  }
}
