import 'package:core_contract/core_contract.dart';
import 'package:flutter/material.dart';

import 'settings_page.dart';

/// 设置模块。
class SettingsModule implements AppModule {
  const SettingsModule();

  @override
  String get id => 'settings';

  @override
  String get title => '设置';

  @override
  IconData get icon => Icons.settings_outlined;

  @override
  int get order => 20;

  @override
  NavPlacement get nav => NavPlacement.rail;

  @override
  List<RouteSpec> get routes => const <RouteSpec>[
        RouteSpec(path: '/settings', builder: _buildPage),
      ];

  @override
  void register(ServiceRegistry registry) {
    // P0 无对外能力；P3 起注册"设置项只读快照"等接口。
  }
}

Widget _buildPage(BuildContext context) => const SettingsPage();

/// 全项目唯一的设置模块实例，在 composition_root 里被装配。
const AppModule settingsModule = SettingsModule();
