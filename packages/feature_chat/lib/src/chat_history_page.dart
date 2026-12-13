import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// 历史对话页（P1 占位）：模块的第二条路由 `/chat/history`。
///
/// 存在的意义是验证"一个模块可以贡献多条路由，且都能被壳的路由表聚合"。
class ChatHistoryPage extends StatelessWidget {
  const ChatHistoryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const Expanded(
          child: AppPagePlaceholder(
            title: '历史对话',
            description: '本页面由 feature_chat 的 /chat/history 路由贡献，验证模块内多路由可达。',
            items: <String>[
              'P3：会话列表、检索与重命名',
              'P3：按模型与时间过滤历史记录',
            ],
            icon: Icons.history,
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => GoRouter.of(context).go('/chat'),
              icon: const Icon(Icons.arrow_back),
              label: const Text('返回对话'),
            ),
          ),
        ),
      ],
    );
  }
}
