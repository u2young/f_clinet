import 'package:core_contract/core_contract.dart';
import 'package:flutter/material.dart';

import 'chat_history_page.dart';
import 'chat_page.dart';

/// 对话模块。
///
/// 本模块不允许 import 其他 feature_*，也不允许 import llm_runtime：
/// 需要推理能力时从 [ServiceRegistry.findOrNull] 取接口，取不到就降级。
class ChatModule implements AppModule {
  const ChatModule();

  @override
  String get id => 'chat';

  @override
  String get title => '对话';

  @override
  IconData get icon => Icons.chat_bubble_outline;

  @override
  int get order => 10;

  @override
  NavPlacement get nav => NavPlacement.rail;

  @override
  List<RouteSpec> get routes => const <RouteSpec>[
        RouteSpec(path: '/chat', builder: _buildPage, isHome: true),
        RouteSpec(path: '/chat/history', builder: _buildHistoryPage),
      ];

  @override
  void register(ServiceRegistry registry) {
    // P0 无对外能力；P3 在这里注册会话相关的只读接口（若有）。
  }
}

Widget _buildPage(BuildContext context) => const ChatPage();

Widget _buildHistoryPage(BuildContext context) => const ChatHistoryPage();

/// 全项目唯一的对话模块实例，在 composition_root 里被装配。
const AppModule chatModule = ChatModule();
