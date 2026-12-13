import 'dart:async';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

import 'app_router.dart';

/// 应用根组件：装配模块、注册服务、渲染路由与骨架。
///
/// 只认识契约（[AppModule]）与路由聚合器（[AppRouter]），不认识任何具体模块；
/// 模块清单由装配点 `composition_root.dart` 提供，因此增删模块无需改动本文件。
class AppBootstrap extends StatefulWidget {
  const AppBootstrap({super.key, required this.modules});

  /// 装配清单（来自装配点）。
  final List<AppModule> modules;

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  final ServiceRegistry _registry = ServiceRegistry();
  late final AppRouter _appRouter = AppRouter(modules: widget.modules);
  late final AppPaths _paths = AppPaths.forApp('f_clinet');
  late final AppConfigStore _configStore =
      AppConfigStore(File(_paths.configFile));

  @override
  void initState() {
    super.initState();
    final AppLogger? logger = AppLogger.current;
    // 基础能力先于模块注册：模块可以按类型取用，不必知道路径规则。
    _registry.register<AppPaths>(_paths);
    _registry.register<AppConfigStore>(_configStore);
    // 先触发路由表构建：路由冲突在启动期直接失败，而不是等用户点到才崩。
    final List<AppModule> modules = _appRouter.modules;
    for (final AppModule module in modules) {
      module.register(_registry);
      logger?.info(
        '已装配模块 ${module.id}（${module.routes.length} 条路由）',
        tag: 'bootstrap',
      );
    }
    logger?.info(
      '路由表就绪：${_appRouter.navEntries.length} 个导航项，'
      '首页 ${_appRouter.initialLocation}',
      tag: 'bootstrap',
    );
  }

  @override
  void dispose() {
    // 推理能力的释放是异步的（等待 worker isolate 退出），先单独通知。
    final LlmService? llm = _registry.findOrNull<LlmService>();
    if (llm != null) {
      unawaited(llm.dispose());
    }
    _appRouter.dispose();
    _registry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      registry: _registry,
      child: MaterialApp.router(
        title: 'f_clinet',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        routerConfig: _appRouter.router,
      ),
    );
  }
}
