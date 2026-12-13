import 'package:core_contract/core_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shell/composition_root.dart';

/// 装配清单的契约测试：只断言"任何模块都必须满足"的规则，
/// 不枚举具体模块，因此删掉某个模块后本测试仍然通过。
void main() {
  test('装配清单至少有一个模块', () {
    expect(kModules, isNotEmpty);
  });

  test('模块 id 唯一且非空', () {
    final List<String> ids = kModules.map((AppModule module) => module.id).toList();
    expect(ids.every((String id) => id.isNotEmpty), isTrue);
    expect(ids.toSet().length, ids.length, reason: '存在重复模块 id：$ids');
  });

  test('模块 order 唯一（保证导航顺序稳定）', () {
    final List<int> orders = kModules.map((AppModule module) => module.order).toList();
    expect(orders.toSet().length, orders.length, reason: '存在重复 order：$orders');
  });

  test('模块 title 非空', () {
    for (final AppModule module in kModules) {
      expect(module.title.trim().isNotEmpty, isTrue, reason: '模块 ${module.id} 的 title 为空');
    }
  });

  test('路由 path 全局唯一', () {
    final List<String> paths = <String>[
      for (final AppModule module in kModules)
        for (final RouteSpec spec in module.routes) spec.path,
    ];
    expect(paths.toSet().length, paths.length, reason: '存在重复路由：$paths');
  });

  test('路由 path 必须以模块 id 为前缀', () {
    for (final AppModule module in kModules) {
      for (final RouteSpec spec in module.routes) {
        expect(
          spec.path == '/${module.id}' || spec.path.startsWith('/${module.id}/'),
          isTrue,
          reason: '模块 ${module.id} 的路由 ${spec.path} 未带模块前缀',
        );
      }
    }
  });

  test('nav 合法：有导航位置的模块必须有路由且最多一个 isHome', () {
    for (final AppModule module in kModules) {
      if (module.nav == NavPlacement.none) {
        continue;
      }
      expect(
        module.routes.isNotEmpty,
        isTrue,
        reason: '模块 ${module.id} 声明了 ${module.nav}，但没有任何路由',
      );
      final int homeCount = module.routes
          .where((RouteSpec spec) => spec.isHome)
          .length;
      expect(homeCount, lessThanOrEqualTo(1), reason: '模块 ${module.id} 声明了多个 isHome');
    }
  });

  test('nav 合法：rail 模块的导航落点可解析', () {
    final List<AppModule> railModules = kModules
        .where((AppModule module) => module.nav == NavPlacement.rail)
        .toList();
    for (final AppModule module in railModules) {
      final RouteSpec route = module.routes.firstWhere(
        (RouteSpec spec) => spec.isHome,
        orElse: () => module.routes.first,
      );
      expect(route.path.startsWith('/${module.id}'), isTrue);
    }
  });

  test('register 可以被调用且不抛异常', () {
    final ServiceRegistry registry = ServiceRegistry();
    for (final AppModule module in kModules) {
      module.register(registry);
    }
    registry.dispose();
  });
}
