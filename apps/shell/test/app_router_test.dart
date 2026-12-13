import 'package:core_contract/core_contract.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shell/app_router.dart';
import 'package:shell/composition_root.dart';

/// 测试替身：声明若干条路由的假模块。
class _FakeModule implements AppModule {
  _FakeModule({
    required this.id,
    required this.paths,
    this.homePath,
    this.order = 10,
    this.nav = NavPlacement.rail,
    this.title = '假模块',
  });

  @override
  final String id;

  /// 需要注册的路径。
  final List<String> paths;

  /// 标记为 isHome 的路径。
  final String? homePath;

  @override
  final int order;

  @override
  final NavPlacement nav;

  @override
  final String title;

  @override
  IconData get icon => Icons.extension_outlined;

  @override
  List<RouteSpec> get routes => <RouteSpec>[
        for (final String path in paths)
          RouteSpec(
            path: path,
            builder: (BuildContext context) => Text(path),
            isHome: path == homePath,
          ),
      ];

  @override
  void register(ServiceRegistry registry) {}
}

void main() {
  testWidgets('kModules 的每条路由都可达且不落到 404', (WidgetTester tester) async {
    final AppRouter appRouter = AppRouter(modules: kModules);
    addTearDown(appRouter.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: appRouter.router));
    await tester.pumpAndSettle();

    for (final AppModule module in appRouter.modules) {
      for (final RouteSpec spec in module.routes) {
        appRouter.router.go(spec.path);
        await tester.pumpAndSettle();

        expect(
          appRouter.router.routeInformationProvider.value.uri.path,
          spec.path,
          reason: '导航到 ${spec.path} 失败',
        );
        expect(find.byType(AppNotFoundPage), findsNothing);
        expect(find.byType(AppScaffold), findsOneWidget);
      }
    }
  });

  testWidgets('未知路径渲染 404 页并显示原始路径', (WidgetTester tester) async {
    final AppRouter appRouter = AppRouter(modules: kModules);
    addTearDown(appRouter.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: appRouter.router));
    await tester.pumpAndSettle();

    appRouter.router.go('/no-such-page');
    await tester.pumpAndSettle();

    expect(find.byType(AppNotFoundPage), findsOneWidget);
    expect(find.text('页面不存在'), findsOneWidget);
    expect(find.text('/no-such-page'), findsOneWidget);
  });

  testWidgets('子路由下导航栏仍选中所属模块', (WidgetTester tester) async {
    final AppModule? owner = _firstModuleWithSubRoute(kModules);
    if (owner == null) {
      return;
    }
    final AppRouter appRouter = AppRouter(modules: kModules);
    addTearDown(appRouter.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: appRouter.router));
    await tester.pumpAndSettle();

    final RouteSpec subRoute = owner.routes.firstWhere(
      (RouteSpec spec) => spec.path != owner.routes.first.path,
    );
    appRouter.router.go(subRoute.path);
    await tester.pumpAndSettle();

    final AppScaffold scaffold = tester.widget<AppScaffold>(
      find.byType(AppScaffold),
    );
    expect(scaffold.selectedIndex, appRouter.indexForLocation(subRoute.path));
    expect(scaffold.selectedIndex, greaterThanOrEqualTo(0));
  });

  testWidgets('点击导航项切换页面', (WidgetTester tester) async {
    // 导航栏在窄屏只显示图标，测试里用宽屏保证文案可见。
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final AppRouter appRouter = AppRouter(modules: kModules);
    addTearDown(appRouter.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: appRouter.router));
    await tester.pumpAndSettle();

    if (appRouter.navEntries.length < 2) {
      return;
    }
    final AppNavEntry target = appRouter.navEntries[1];

    await tester.tap(find.text(target.module.title).first);
    await tester.pumpAndSettle();

    expect(
      appRouter.router.routeInformationProvider.value.uri.path,
      target.route.path,
    );
  });

  test('路由路径冲突在构造时抛 StateError', () {
    expect(
      () => AppRouter(
        modules: <AppModule>[
          _FakeModule(id: 'dup', paths: <String>['/dup'], homePath: '/dup'),
          _FakeModule(
            id: 'dup',
            paths: <String>['/dup'],
            order: 20,
            title: '冲突模块',
          ),
        ],
      ),
      throwsA(
        isA<StateError>().having(
          (StateError error) => error.message,
          'message',
          contains('路由路径冲突'),
        ),
      ),
    );
  });

  test('有导航位置却没有路由时构造失败', () {
    expect(
      () => AppRouter(
        modules: <AppModule>[
          _FakeModule(
            id: 'empty',
            paths: <String>[],
            nav: NavPlacement.rail,
          ),
        ],
      ),
      throwsA(
        isA<StateError>().having(
          (StateError error) => error.message,
          'message',
          contains('没有任何路由'),
        ),
      ),
    );
  });
}

/// 找出第一个有两条以上路由的模块；没有则返回 null。
AppModule? _firstModuleWithSubRoute(List<AppModule> modules) {
  for (final AppModule module in modules) {
    if (module.routes.length > 1) {
      return module;
    }
  }
  return null;
}
