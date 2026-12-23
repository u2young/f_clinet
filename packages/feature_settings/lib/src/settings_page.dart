import 'dart:async';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

/// 设置页：本地模型状态 + 生成参数。
///
/// 参数写入 [AppConfigStore]（JSON 文件），对话页下一轮发送时读取；
/// 推理能力通过 [ServiceRegistry.findOrNull] 获取，缺失时只展示"未启用"。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppConfigStore? _config;
  AppPaths? _paths;
  LlmService? _llm;
  SettingsEntry? _settingsEntry;
  LlmStatus? _status;
  StreamSubscription<LlmStatus>? _statusSubscription;
  LlmParameters _parameters = const LlmParameters();
  bool _loading = true;
  bool _dirty = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_config != null) {
      return;
    }
    final ServiceRegistry? registry = AppScope.maybeOf(context);
    _config = registry?.findOrNull<AppConfigStore>();
    _paths = registry?.findOrNull<AppPaths>();
    _llm = registry?.findOrNull<LlmService>();
    _settingsEntry = registry?.findOrNull<SettingsEntry>();
    _status = _llm?.status;
    _statusSubscription = _llm?.statusChanges.listen((LlmStatus next) {
      if (mounted) {
        setState(() => _status = next);
      }
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    final AppConfigStore? config = _config;
    if (config != null) {
      final Map<String, Object?>? raw =
          await config.get<Map<String, Object?>>(LlmParameters.storageKey);
      if (raw != null) {
        _parameters = LlmParameters.fromJson(raw);
      }
    }
    if (mounted) {
      setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    final AppConfigStore? config = _config;
    if (config == null) {
      return;
    }
    await config.set(LlmParameters.storageKey, _parameters.toJson());
    if (!mounted) {
      return;
    }
    setState(() => _dirty = false);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已保存，下一轮对话生效；n_ctx/线程数改动会在下一轮重新加载引擎')),
    );
  }

  void _update(LlmParameters next) {
    setState(() {
      _parameters = next;
      _dirty = true;
    });
  }

  @override
  void dispose() {
    unawaited(_statusSubscription?.cancel());
    super.dispose();
  }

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
                '本地推理参数保存后从下一轮对话开始生效；所有数据只保存在本机。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              if (_loading)
                const LinearProgressIndicator()
              else ...<Widget>[
                _buildModelCard(theme),
                const SizedBox(height: AppSpacing.lg),
                _buildParameterCard(theme),
                if (_settingsEntry != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.lg),
                  _buildEntryCard(theme, _settingsEntry!),
                ],
                const SizedBox(height: AppSpacing.lg),
                Row(
                  children: <Widget>[
                    FilledButton.icon(
                      key: const Key('settings-save'),
                      onPressed: _dirty ? _save : null,
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('保存参数'),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    TextButton(
                      onPressed: _dirty
                          ? () => _update(const LlmParameters())
                          : null,
                      child: const Text('恢复默认'),
                    ),
                    const Spacer(),
                    if (_dirty)
                      Text(
                        '有未保存的改动',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildModelCard(ThemeData theme) {
    final LlmStatus? status = _status;
    final String statusText;
    if (_llm == null) {
      statusText = '未启用（当前版本未装配推理模块）';
    } else if (status == null) {
      statusText = '状态未知';
    } else {
      statusText = status.message.isEmpty ? status.kind.label : status.message;
    }
    return _Card(
      title: '本地模型',
      icon: Icons.memory_outlined,
      children: <Widget>[
        _InfoRow(
          label: '状态',
          value: statusText,
          valueColor: status?.isReady == true
              ? theme.colorScheme.primary
              : theme.colorScheme.onSurfaceVariant,
        ),
        if (status?.modelName != null)
          _InfoRow(label: '模型', value: status!.modelName!),
        _InfoRow(
          label: '模型目录',
          value: _paths?.modelsDir ?? '未知',
        ),
        const _InfoRow(label: '运行方式', value: '本地 CPU 推理，数据不出设备'),
      ],
    );
  }

  /// 能力模块贡献的设置入口（如"诊断"）；模块被删除时整块消失。
  Widget _buildEntryCard(ThemeData theme, SettingsEntry entry) {
    return _Card(
      title: entry.title,
      icon: entry.icon,
      children: <Widget>[
        ListTile(
          key: const Key('settings-diagnostics'),
          title: Text(entry.title),
          subtitle: Text(entry.description),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => entry.open(context),
        ),
      ],
    );
  }

  Widget _buildParameterCard(ThemeData theme) {
    return _Card(
      title: '生成参数',
      icon: Icons.tune,
      children: <Widget>[
        _SliderRow(
          label: 'Temperature',
          value: _parameters.temperature.toStringAsFixed(2),
          slider: Slider(
            key: const Key('settings-temperature'),
            value: _parameters.temperature,
            min: 0,
            max: 1.5,
            divisions: 30,
            label: _parameters.temperature.toStringAsFixed(2),
            onChanged: (double value) =>
                _update(_parameters.copyWith(temperature: value)),
          ),
        ),
        _SliderRow(
          label: '最大生成 token',
          value: '${_parameters.maxTokens}',
          slider: Slider(
            key: const Key('settings-max-tokens'),
            value: _parameters.maxTokens.toDouble(),
            min: 32,
            max: 1024,
            divisions: 31,
            label: '${_parameters.maxTokens}',
            onChanged: (double value) => _update(
              _parameters.copyWith(maxTokens: (value / 32).round() * 32),
            ),
          ),
        ),
        _SliderRow(
          label: '推理线程数',
          value: _parameters.nThreads == 0 ? '自动' : '${_parameters.nThreads}',
          slider: Slider(
            key: const Key('settings-threads'),
            value: _parameters.nThreads.toDouble(),
            min: 0,
            max: 16,
            divisions: 16,
            label: _parameters.nThreads == 0 ? '自动' : '${_parameters.nThreads}',
            onChanged: (double value) =>
                _update(_parameters.copyWith(nThreads: value.round())),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text('上下文长度 n_ctx', style: theme.textTheme.bodyMedium),
              ),
              DropdownButton<int>(
                key: const Key('settings-nctx'),
                value: _parameters.nCtx,
                items: const <DropdownMenuItem<int>>[
                  DropdownMenuItem<int>(value: 512, child: Text('512')),
                  DropdownMenuItem<int>(value: 1024, child: Text('1024')),
                  DropdownMenuItem<int>(value: 2048, child: Text('2048')),
                  DropdownMenuItem<int>(value: 4096, child: Text('4096')),
                ],
                onChanged: (int? value) {
                  if (value != null) {
                    _update(_parameters.copyWith(nCtx: value));
                  }
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    required this.title,
    required this.icon,
    required this.children,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.xs,
            ),
            child: Row(
              children: <Widget>[
                Icon(icon, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: AppSpacing.sm),
                Text(title, style: theme.textTheme.titleSmall),
              ],
            ),
          ),
          ...children,
          const SizedBox(height: AppSpacing.xs),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall?.copyWith(color: valueColor),
            ),
          ),
        ],
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.slider,
  });

  final String label;
  final String value;
  final Widget slider;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(label, style: theme.textTheme.bodyMedium),
              ),
              Text(
                value,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        slider,
      ],
    );
  }
}
