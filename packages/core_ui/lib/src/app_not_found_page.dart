import 'package:flutter/material.dart';

import 'app_theme.dart';

/// 404 页：路由表里没有匹配的路径时由壳渲染。
///
/// 只显示"路径不存在"，不做"猜想去哪"的重定向 —— 路由由模块自行声明，
/// 壳不持有任何模块知识，避免删除模块后留下指向已删页面的跳转。
class AppNotFoundPage extends StatelessWidget {
  const AppNotFoundPage({super.key, required this.location});

  /// 未匹配的原始路径（含 query），便于用户/日志定位。
  final String location;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.explore_off_outlined,
                  size: 48,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: AppSpacing.md),
                Text('页面不存在', style: theme.textTheme.headlineSmall),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  location,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Text(
                  '该路径未由任何已装配模块注册。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
