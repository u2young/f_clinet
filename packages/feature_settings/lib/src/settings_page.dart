import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

/// 设置页（P0 占位）。
///
/// P0 只展示只读占位项，所有"用到别人提供的东西"的入口后续一律走
/// `ServiceRegistry.findOrNull`，取不到就置灰，保证删除模块后仍能运行。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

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
              Text('设置', style: theme.textTheme.headlineSmall),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '本页面由 feature_settings 模块贡献。P0 仅验证装配链路，下列配置项尚未接线。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Card(
                elevation: 0,
                color: theme.colorScheme.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  side: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
                child: const Column(
                  children: <Widget>[
                    _SettingRow(
                      icon: Icons.palette_outlined,
                      title: '主题',
                      value: '跟随系统',
                    ),
                    Divider(height: 1),
                    _SettingRow(
                      icon: Icons.memory_outlined,
                      title: '本地模型',
                      value: '未启用（P2 接入）',
                    ),
                    Divider(height: 1),
                    _SettingRow(
                      icon: Icons.storage_outlined,
                      title: '模型目录',
                      value: '应用数据目录 /models（P3 接入）',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.title,
    required this.value,
  });

  final IconData icon;
  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return ListTile(
      leading: Icon(icon, color: theme.colorScheme.onSurfaceVariant),
      title: Text(title),
      trailing: Text(
        value,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
