import 'package:flutter/material.dart';

import 'app_theme.dart';

/// 左侧导航项（由壳根据模块清单生成，组件本身不认识模块）。
@immutable
class AppNavDestination {
  const AppNavDestination({required this.label, required this.icon});

  /// 导航文案。
  final String label;

  /// 导航图标。
  final IconData icon;
}

/// 应用骨架：左侧导航 + 右侧内容区。
///
/// 只接受"导航项 + 当前选中下标 + 内容"，不包含任何模块判断逻辑，
/// 因此新增/删除模块无需改动本组件。
class AppScaffold extends StatelessWidget {
  const AppScaffold({
    super.key,
    required this.title,
    required this.destinations,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.child,
  });

  /// 左上角应用名。
  final String title;

  /// 导航项，按壳传入的顺序展示。
  final List<AppNavDestination> destinations;

  /// 当前选中项下标。
  final int selectedIndex;

  /// 选中回调。
  final ValueChanged<int> onDestinationSelected;

  /// 内容区。
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      body: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          // 宽屏显示文字导航，窄屏折叠为图标导航。
          final bool extended = constraints.maxWidth >= 1000;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              SizedBox(
                width: extended ? 216 : 88,
                child: _AppRail(
                  title: title,
                  extended: extended,
                  destinations: destinations,
                  selectedIndex: selectedIndex,
                  onDestinationSelected: onDestinationSelected,
                ),
              ),
              VerticalDivider(width: 1, color: theme.colorScheme.outlineVariant),
              Expanded(child: child),
            ],
          );
        },
      ),
    );
  }
}

/// 自绘左侧导航。
///
/// 不用 [NavigationRail] 的原因：它强制要求至少两个导航项，而裁剪后的
/// SKU 可能只剩一个模块，自绘可避免"删到只剩一个模块就崩"。
class _AppRail extends StatelessWidget {
  const _AppRail({
    required this.title,
    required this.extended,
    required this.destinations,
    required this.selectedIndex,
    required this.onDestinationSelected,
  });

  final String title;
  final bool extended;
  final List<AppNavDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.lg,
            ),
            child: extended
                ? Text(title, style: theme.textTheme.titleMedium)
                : Center(
                    child: Icon(Icons.apps, color: theme.colorScheme.primary),
                  ),
          ),
          for (int i = 0; i < destinations.length; i++)
            _RailItem(
              destination: destinations[i],
              selected: i == selectedIndex,
              extended: extended,
              onTap: () => onDestinationSelected(i),
            ),
        ],
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.destination,
    required this.selected,
    required this.extended,
    required this.onTap,
  });

  final AppNavDestination destination;
  final bool selected;
  final bool extended;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color foreground = selected
        ? theme.colorScheme.onSecondaryContainer
        : theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs / 2,
      ),
      child: Material(
        color: selected
            ? theme.colorScheme.secondaryContainer
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm + AppSpacing.xs,
              vertical: AppSpacing.sm + AppSpacing.xs,
            ),
            child: Row(
              mainAxisAlignment: extended
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              children: <Widget>[
                Icon(destination.icon, size: 20, color: foreground),
                if (extended) ...<Widget>[
                  const SizedBox(width: AppSpacing.md),
                  Flexible(
                    child: Text(
                      destination.label,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: foreground,
                        fontWeight: selected ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
