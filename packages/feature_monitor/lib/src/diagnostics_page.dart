import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:core_contract/core_contract.dart';
import 'package:core_ui/core_ui.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'diagnostics_service.dart';

/// 诊断面板：7 个区块，全部读取 [DiagnosticsSink.snapshot]。
///
/// 只读聚合层、不直接读 JSONL；每秒刷新一次，页面关闭即停止。
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  DiagnosticsSink? _sink;
  bool _resolved = false;
  Timer? _timer;
  bool _exporting = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_resolved) {
      return;
    }
    _resolved = true;
    _sink = AppScope.maybeOf(context)?.findOrNull<DiagnosticsSink>();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copyEnvironment(MetricsSnapshot snapshot) async {
    final String text = const JsonEncoder.withIndent(' ')
        .convert(snapshot.environment);
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('环境信息已复制')),
      );
    }
  }

  Future<void> _export() async {
    final DiagnosticsSink? sink = _sink;
    if (sink is! DiagnosticsService || _exporting) {
      return;
    }
    setState(() => _exporting = true);
    try {
      final String path = await sink.exportBundle();
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('诊断包已导出：$path')),
      );
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导出失败：$error')),
      );
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final DiagnosticsSink? sink = _sink;
    if (sink == null) {
      return const AppPagePlaceholder(
        title: '本版本未启用诊断',
        description: '当前装配清单里没有监控模块，所有打点会退化为空操作。',
        icon: Icons.monitor_heart_outlined,
      );
    }
    final MetricsSnapshot snapshot = sink.snapshot();
    final ThemeData theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('诊断', style: theme.textTheme.headlineSmall),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          '所有数据只保存在本机，不上传；导出包默认脱敏。'
                          '刷新时间 ${_formatTime(snapshot.generatedAt)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: () => setState(() {}),
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              _SectionCard(
                title: '启动',
                icon: Icons.rocket_launch_outlined,
                child: _StartupSection(startups: snapshot.startups),
              ),
              const SizedBox(height: AppSpacing.lg),
              _SectionCard(
                title: '运行',
                icon: Icons.speed_outlined,
                child: _RuntimeSection(
                  cpuSeries: snapshot.cpuSeries,
                  memorySeries: snapshot.memorySeries,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              _SectionCard(
                title: '流畅度',
                icon: Icons.animation,
                child: _FrameSection(stats: snapshot.frames),
              ),
              const SizedBox(height: AppSpacing.lg),
              _SectionCard(
                title: '推理',
                icon: Icons.memory_outlined,
                child: _InferenceSection(records: snapshot.inference),
              ),
              const SizedBox(height: AppSpacing.lg),
              _SectionCard(
                title: '错误',
                icon: Icons.bug_report_outlined,
                child: _ErrorSection(errors: snapshot.errors),
              ),
              const SizedBox(height: AppSpacing.lg),
              _SectionCard(
                title: '环境',
                icon: Icons.computer_outlined,
                trailing: IconButton(
                  tooltip: '复制环境信息',
                  onPressed: () => _copyEnvironment(snapshot),
                  icon: const Icon(Icons.copy_all_outlined, size: 18),
                ),
                child: _EnvironmentSection(environment: snapshot.environment),
              ),
              const SizedBox(height: AppSpacing.lg),
              _SectionCard(
                title: '自查',
                icon: Icons.health_and_safety_outlined,
                child: _OverheadSection(
                  overhead: snapshot.overhead,
                  exporting: _exporting,
                  canExport: sink is DiagnosticsService,
                  onExport: _export,
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
            ],
          ),
        ),
      ),
    );
  }
}

String _formatTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.icon,
    required this.child,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;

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
              AppSpacing.sm,
              AppSpacing.xs,
            ),
            child: Row(
              children: <Widget>[
                Icon(icon, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: AppSpacing.sm),
                Text(title, style: theme.textTheme.titleSmall),
                const Spacer(),
                if (trailing != null) trailing!,
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: child,
          ),
        ],
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Text(
        text,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 启动

class _StartupSection extends StatelessWidget {
  const _StartupSection({required this.startups});

  final List<StartupRecord> startups;

  @override
  Widget build(BuildContext context) {
    if (startups.isEmpty) {
      return const _Hint('还没有启动记录（首帧后写入）');
    }
    final ThemeData theme = Theme.of(context);
    final List<double> totals = startups
        .map((StartupRecord record) => record.marks.processToFirstFrameMs ?? 0)
        .where((double value) => value > 0)
        .toList()
      ..sort();
    final String median = totals.isEmpty
        ? '—'
        : '${totals[totals.length ~/ 2].toStringAsFixed(0)} ms';
    final String p95 = totals.isEmpty
        ? '—'
        : '${totals[math.max(0, (totals.length * 0.95).round() - 1)].toStringAsFixed(0)} ms';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '中位数 $median · P95 $p95 · 最近 ${startups.length} 次',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (final StartupRecord record in startups.reversed.take(10))
          _StartupRow(record: record),
      ],
    );
  }
}

class _StartupRow extends StatelessWidget {
  const _StartupRow({required this.record});

  final StartupRecord record;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final StartupMarks marks = record.marks;
    final double total = marks.processToFirstFrameMs ?? 0;
    final double boot = marks.processToDartMainMs ?? 0;
    final double frame = marks.dartMainToFrameMs ?? math.max(0, total - boot);
    final double safeTotal = total <= 0 ? math.max(1, boot + frame) : total;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 56,
            child: Text(
              _formatTime(record.at),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          SizedBox(
            width: 52,
            child: Text(
              marks.isWarm ? '热' : '冷',
              style: theme.textTheme.labelSmall?.copyWith(
                color: marks.isWarm
                    ? theme.colorScheme.tertiary
                    : theme.colorScheme.primary,
              ),
            ),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                height: 12,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      flex: math.max(1, ((boot / safeTotal) * 1000).round()),
                      child: Container(color: theme.colorScheme.primary),
                    ),
                    Expanded(
                      flex: math.max(1, ((frame / safeTotal) * 1000).round()),
                      child: Container(color: theme.colorScheme.tertiary),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 96,
            child: Text(
              '${total.toStringAsFixed(0)} ms'
              '${marks.processToModelReadyMs == null ? '' : ' · 模型 ${marks.processToModelReadyMs!.toStringAsFixed(0)}'}',
              textAlign: TextAlign.right,
              style: theme.textTheme.labelSmall,
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ 运行

class _RuntimeSection extends StatelessWidget {
  const _RuntimeSection({required this.cpuSeries, required this.memorySeries});

  final List<SamplePoint> cpuSeries;
  final List<SamplePoint> memorySeries;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final double latestCpu = cpuSeries.isEmpty ? 0 : cpuSeries.last.value;
    final double latestMemory = memorySeries.isEmpty ? 0 : memorySeries.last.value;
    final double maxCpu = math.max(
      10,
      cpuSeries.fold<double>(0, (double max, SamplePoint p) => math.max(max, p.value)),
    );
    final double maxMemory = math.max(
      64,
      memorySeries.fold<double>(
        0,
        (double max, SamplePoint p) => math.max(max, p.value),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              'CPU ${latestCpu.toStringAsFixed(1)}%（单核口径）',
              style: theme.textTheme.bodySmall,
            ),
            const Spacer(),
            Text(
              '内存 ${latestMemory.toStringAsFixed(1)} MB',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _LineChart(
          series: cpuSeries,
          maxY: maxCpu,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: AppSpacing.sm),
        _LineChart(
          series: memorySeries,
          maxY: maxMemory,
          color: theme.colorScheme.tertiary,
        ),
      ],
    );
  }
}

class _LineChart extends StatelessWidget {
  const _LineChart({
    required this.series,
    required this.maxY,
    required this.color,
  });

  final List<SamplePoint> series;
  final double maxY;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (series.isEmpty) {
      return const _Hint('暂无采样（采集器未就绪或该平台未实现）');
    }
    final List<FlSpot> spots = <FlSpot>[
      for (int i = 0; i < series.length; i++)
        FlSpot(i.toDouble(), series[i].value),
    ];
    return SizedBox(
      height: 120,
      child: LineChart(
        LineChartData(
          minX: 0,
          maxX: math.max(1, series.length - 1).toDouble(),
          minY: 0,
          maxY: maxY <= 0 ? 1 : maxY,
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          titlesData: const FlTitlesData(
            topTitles: AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            rightTitles: AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(showTitles: true, reservedSize: 34),
            ),
          ),
          lineBarsData: <LineChartBarData>[
            LineChartBarData(
              spots: spots,
              isCurved: false,
              barWidth: 1.6,
              color: color,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                color: color.withValues(alpha: 0.08),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 流畅度

class _FrameSection extends StatelessWidget {
  const _FrameSection({required this.stats});

  final FrameStats stats;

  @override
  Widget build(BuildContext context) {
    if (stats.frames == 0) {
      return const _Hint('还没有帧数据（5 s 聚合一次）');
    }
    final ThemeData theme = Theme.of(context);
    final List<int> counts = <int>[
      stats.lt8,
      stats.m8to16,
      stats.m16to33,
      stats.gt33,
    ];
    final int maxCount = counts.fold<int>(1, math.max);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '帧 ${stats.frames} · 均值 ${stats.avgMs.toStringAsFixed(1)} ms · '
          'P95 ${stats.p95Ms.toStringAsFixed(1)} ms · '
          '最长 ${stats.maxMs.toStringAsFixed(1)} ms · 卡顿 ${stats.jankCount}',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: 120,
          child: BarChart(
            BarChartData(
              maxY: maxCount.toDouble(),
              gridData: const FlGridData(show: false),
              borderData: FlBorderData(show: false),
              barGroups: <BarChartGroupData>[
                for (int i = 0; i < counts.length; i++)
                  BarChartGroupData(
                    x: i,
                    barRods: <BarChartRodData>[
                      BarChartRodData(
                        toY: counts[i].toDouble(),
                        width: 26,
                        color: i == 3
                            ? theme.colorScheme.error
                            : theme.colorScheme.primary,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ],
                  ),
              ],
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                leftTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: true, reservedSize: 28),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 24,
                    getTitlesWidget: (double value, TitleMeta meta) {
                      const List<String> labels = <String>[
                        '<8',
                        '8-16',
                        '16-33',
                        '>33',
                      ];
                      final int index = value.toInt();
                      if (index < 0 || index >= labels.length) {
                        return const SizedBox.shrink();
                      }
                      return Text(
                        labels[index],
                        style: theme.textTheme.labelSmall,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ 推理

class _InferenceSection extends StatelessWidget {
  const _InferenceSection({required this.records});

  final List<InferenceRecord> records;

  @override
  Widget build(BuildContext context) {
    if (records.isEmpty) {
      return const _Hint('还没有推理记录（完成一轮对话后写入）');
    }
    final ThemeData theme = Theme.of(context);
    final List<InferenceRecord> recent =
        records.length <= 10 ? records : records.sublist(records.length - 10);
    final double maxFirst = recent.fold<double>(
      1,
      (double max, InferenceRecord record) =>
          math.max(max, record.firstTokenMs ?? 0),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '最近 ${recent.length} 轮：首 token（ms）与吞吐',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          height: 120,
          child: BarChart(
            BarChartData(
              maxY: maxFirst,
              gridData: const FlGridData(show: false),
              borderData: FlBorderData(show: false),
              barGroups: <BarChartGroupData>[
                for (int i = 0; i < recent.length; i++)
                  BarChartGroupData(
                    x: i,
                    barRods: <BarChartRodData>[
                      BarChartRodData(
                        toY: recent[i].firstTokenMs ?? 0,
                        width: 18,
                        color: theme.colorScheme.secondary,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ],
                  ),
              ],
              titlesData: const FlTitlesData(
                topTitles: AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(showTitles: true, reservedSize: 32),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        for (final InferenceRecord record in recent.reversed.take(5))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              '${_formatTime(record.at)} · '
              '首字 ${record.firstTokenMs?.toStringAsFixed(0) ?? '—'} ms · '
              '${record.tokensPerSecond.toStringAsFixed(1)} tok/s · '
              '${record.tokenCount} tokens'
              '${record.loadMs == null ? '' : ' · 加载 ${record.loadMs!.toStringAsFixed(0)} ms'}',
              style: theme.textTheme.labelSmall,
            ),
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------ 错误

class _ErrorSection extends StatelessWidget {
  const _ErrorSection({required this.errors});

  final List<ErrorGroup> errors;

  @override
  Widget build(BuildContext context) {
    if (errors.isEmpty) {
      return const _Hint('暂无错误记录');
    }
    final ThemeData theme = Theme.of(context);
    return Column(
      children: <Widget>[
        for (final ErrorGroup group in errors)
          ExpansionTile(
            key: PageStorageKey<String>(group.signature),
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: AppSpacing.sm),
            title: Text(
              '${group.count} × ${group.message}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
            subtitle: Text(
              '${group.code ?? '—'} · 首次 ${_formatTime(group.firstAt)} · '
              '最近 ${_formatTime(group.lastAt)}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            children: <Widget>[
              if (group.stack == null)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('（无堆栈）'),
                )
              else
                Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    group.stack!,
                    style: theme.textTheme.labelSmall,
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------ 环境

class _EnvironmentSection extends StatelessWidget {
  const _EnvironmentSection({required this.environment});

  final Map<String, Object?> environment;

  @override
  Widget build(BuildContext context) {
    if (environment.isEmpty) {
      return const _Hint('环境信息尚未采集');
    }
    final ThemeData theme = Theme.of(context);
    final List<MapEntry<String, Object?>> entries = environment.entries.toList();
    return Column(
      children: <Widget>[
        for (final MapEntry<String, Object?> entry in entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 120,
                  child: Text(
                    entry.key,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Expanded(
                  child: SelectableText(
                    '${entry.value ?? '—'}',
                    style: theme.textTheme.labelSmall,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------ 自查

class _OverheadSection extends StatelessWidget {
  const _OverheadSection({
    required this.overhead,
    required this.exporting,
    required this.canExport,
    required this.onExport,
  });

  final OverheadStats overhead;
  final bool exporting;
  final bool canExport;
  final Future<void> Function() onExport;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final double diskMb = overhead.diskBytesWritten / (1024 * 1024);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: AppSpacing.xl,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            _Metric(
              label: '采样耗时 P95',
              value: '${overhead.sampleCostP95Ms.toStringAsFixed(2)} ms',
              good: overhead.sampleCostP95Ms <= 2,
            ),
            _Metric(
              label: '进程 RSS',
              value: '${overhead.rssMb.toStringAsFixed(1)} MB',
            ),
            _Metric(
              label: '本次写盘',
              value: '${diskMb.toStringAsFixed(2)} MB',
            ),
            _Metric(
              label: '状态',
              value: overhead.degraded ? '已降级' : '正常',
              good: !overhead.degraded,
            ),
          ],
        ),
        if (overhead.degradeReason != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            overhead.degradeReason!,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Row(
          children: <Widget>[
            FilledButton.icon(
              key: const Key('diagnostics-export'),
              onPressed: canExport && !exporting ? onExport : null,
              icon: exporting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.archive_outlined),
              label: const Text('导出诊断包'),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '近 3 天数据 + 环境 + 最近日志，zip 已脱敏',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value, this.good});

  final String label;
  final String value;
  final bool? good;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            color: good == null
                ? null
                : good!
                    ? theme.colorScheme.primary
                    : theme.colorScheme.error,
          ),
        ),
      ],
    );
  }
}
