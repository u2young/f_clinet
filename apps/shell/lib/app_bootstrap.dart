import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

/// 应用根组件：装配模块、聚合导航、渲染骨架。
///
/// 只认识 [AppModule] 契约，不认识任何具体模块；模块清单由装配点
/// `composition_root.dart` 提供，因此增删模块无需改动本文件。
class AppBootstrap extends StatefulWidget {
  const AppBootstrap({super.key, required this.modules});

  /// assembly 清单（来自装配点）。
  final List<AppModule> modules;

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  final ServiceRegistry _registry = ServiceRegistry();
  late final List<_NavEntry> _entries;
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    final List<AppModule> modules = <AppModule>[...widget.modules]
      ..sort((AppModule a, AppModule b) => a.order.compareTo(b.order));
    final AppLogger? logger = AppLogger.current;
    for (final AppModule module in modules) {
      module.register(_registry);
      logger?.info('已装配模块 ${module.id}（${module.routes.length} 条路由）', tag: 'bootstrap');
    }
    _entries = <_NavEntry>[
      for (final AppModule module in modules)
        if (module.nav == NavPlacement.rail && module.routes.isNotEmpty)
          _NavEntry(module: module, route: module.routes.first),
    ];
    final int homeIndex = _entries.indexWhere((_NavEntry entry) => entry.route.isHome);
    _selected = homeIndex >= 0 ? homeIndex : 0;
  }

  @override
  void dispose() {
    _registry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'f_clinet',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: _buildHome(),
    );
  }

  Widget _buildHome() {
    if (_entries.isEmpty) {
      return const Scaffold(body: Center(child: Text('没有已装配的功能模块')));
    }
    final _NavEntry current = _entries[_selected];
    return AppScaffold(
      title: 'f_clinet',
      destinations: <AppNavDestination>[
        for (final _NavEntry entry in _entries)
          AppNavDestination(label: entry.module.title, icon: entry.module.icon),
      ],
      selectedIndex: _selected,
      onDestinationSelected: (int index) => setState(() => _selected = index),
      child: KeyedSubtree(
        key: ValueKey<String>(current.route.path),
        child: Builder(builder: current.route.builder),
      ),
    );
  }
}

/// 一条导航项：模块 + 该模块在主导航里代表的页面。
class _NavEntry {
  const _NavEntry({required this.module, required this.route});

  final AppModule module;
  final RouteSpec route;
}
