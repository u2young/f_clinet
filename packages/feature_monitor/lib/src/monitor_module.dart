import 'dart:async';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'diagnostics_page.dart';
import 'diagnostics_service.dart';

/// 监控模块：注册 [DiagnosticsSink]、贡献 `/diagnostics` 页面与设置入口。
///
/// 不占主导航；整包删除后其它模块拿到 null 并退回 [NoopDiagnostics]。
class MonitorModule implements AppModule {
  const MonitorModule();

  @override
  String get id => 'diagnostics';

  @override
  String get title => '诊断';

  @override
  IconData get icon => Icons.monitor_heart_outlined;

  @override
  int get order => 25;

  @override
  NavPlacement get nav => NavPlacement.none;

  @override
  List<RouteSpec> get routes => const <RouteSpec>[
        RouteSpec(path: '/diagnostics', builder: _buildPage),
      ];

  @override
  void register(ServiceRegistry registry) {
    final AppPaths? paths = registry.findOrNull<AppPaths>();
    if (paths == null) {
      // 没有路径信息就无法落盘：整块降级，不影响其它模块。
      return;
    }
    final DiagnosticsService service = DiagnosticsService(
      directory: Directory(p.join(paths.rootDir, 'diagnostics')),
      config: registry.findOrNull<AppConfigStore>(),
    );
    registry.register<DiagnosticsSink>(service);
    registry.register<SettingsEntry>(const _DiagnosticsSettingsEntry());
    unawaited(service.start());
  }
}

Widget _buildPage(BuildContext context) => const DiagnosticsPage();

class _DiagnosticsSettingsEntry implements SettingsEntry {
  const _DiagnosticsSettingsEntry();

  @override
  String get title => '诊断';

  @override
  String get description => '启动 / 运行 / 推理指标与本机错误；可导出离线诊断包';

  @override
  IconData get icon => Icons.monitor_heart_outlined;

  @override
  void open(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const DiagnosticsPage(),
      ),
    );
  }
}

/// 全项目唯一的监控模块实例，在 composition_root 里被装配。
const AppModule monitorModule = MonitorModule();
