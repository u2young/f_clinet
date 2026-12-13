import 'package:flutter/material.dart';

import 'app_theme.dart';

/// 通用占位页：说明"本页由哪个模块贡献、后续阶段会补什么"。
///
/// 放在 core_ui 而不是各模块内，是为了让占位页视觉统一，避免模块之间
/// 互相拷贝 UI 代码（模块之间禁止互相 import）。
class AppPagePlaceholder extends StatelessWidget {
  const AppPagePlaceholder({
    super.key,
    required this.title,
    required this.description,
    this.items = const <String>[],
    this.icon = Icons.construction_outlined,
  });

  /// 页面标题。
  final String title;

  /// 一句话说明。
  final String description;

  /// 后续事项列表。
  final List<String> items;

  /// 顶部图标。
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(icon, size: 40, color: theme.colorScheme.primary),
              const SizedBox(height: AppSpacing.md),
              Text(title, style: theme.textTheme.headlineSmall),
              const SizedBox(height: AppSpacing.sm),
              Text(
                description,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (items.isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpacing.lg),
                Card(
                  elevation: 0,
                  color: theme.colorScheme.surfaceContainerLow,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    side: BorderSide(color: theme.colorScheme.outlineVariant),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.lg,
                      vertical: AppSpacing.md,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        for (final String item in items)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.xs,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: 6,
                                    right: AppSpacing.sm,
                                  ),
                                  child: Icon(
                                    Icons.circle,
                                    size: 6,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                Expanded(
                                  child: Text(item, style: theme.textTheme.bodyMedium),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
