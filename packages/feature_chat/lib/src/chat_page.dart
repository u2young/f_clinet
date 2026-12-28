import 'dart:async';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

import 'chat_controller.dart';
import 'data/chat_archive.dart';

/// 对话页：消息流、输入、发送/停止/清空、指标展示。
///
/// 取不到 [LlmService] 时展示"未启用本地模型"，输入区禁用；
/// 取到但未就绪时展示状态与重试入口。
class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  ChatController? _controller;
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  bool _disposed = false;

  /// 侧栏开关；null 表示按窗口宽度自动决定（宽屏默认展开）。
  bool? _sidebarOpen;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) {
      return;
    }
    final ServiceRegistry? registry = AppScope.maybeOf(context);
    final ChatController controller = ChatController(
      service: registry?.findOrNull<LlmService>(),
      config: registry?.findOrNull<AppConfigStore>(),
      // 模型目录：模块被裁剪时拿 null，选择器自动隐藏。
      catalog: registry?.findOrNull<ModelCatalog>(),
      paths: registry?.findOrNull<AppPaths>(),
    );
    controller.addListener(_onControllerChanged);
    _controller = controller;
    unawaited(controller.init());
  }

  void _onControllerChanged() {
    if (_disposed) {
      return;
    }
    setState(() {});
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !_scroll.hasClients) {
        return;
      }
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _send() async {
    final ChatController? controller = _controller;
    if (controller == null) {
      return;
    }
    final String text = _input.text;
    if (text.trim().isEmpty || !controller.canGenerate) {
      return;
    }
    _input.clear();
    await controller.send(text);
  }

  @override
  void dispose() {
    _disposed = true;
    _controller?.removeListener(_onControllerChanged);
    _controller?.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ChatController? controller = _controller;
    if (controller == null) {
      return const SizedBox.shrink();
    }
    if (controller.service == null) {
      return const AppPagePlaceholder(
        title: '本版本未启用本地模型',
        description: '当前装配清单里没有推理能力模块，对话生成不可用；'
            '这是裁剪版本（SKU）的预期表现，而不是错误。',
        items: <String>[
          '删除能力模块后，本页仍能编译并以提示页降级',
          '需要离线对话时，请使用包含 llm 模块的完整版本',
        ],
        icon: Icons.memory_outlined,
      );
    }
    final Widget chat = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _ChatTopBar(
          controller: controller,
          sidebarOpen: _sidebarOpen ?? true,
          onToggleSidebar: () => setState(() {
            _sidebarOpen = !(_sidebarOpen ?? true);
          }),
          onExport: _export,
        ),
        _StatusBanner(
          status: controller.status,
          onRetry: () => unawaited(controller.init()),
        ),
        Expanded(
          child: controller.messages.isEmpty
              ? const _EmptyHint()
              : ListView.builder(
                  key: const Key('chat-messages'),
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xl,
                    vertical: AppSpacing.lg,
                  ),
                  itemCount: controller.messages.length,
                  itemBuilder: (BuildContext context, int index) {
                    return _MessageBubble(
                      message: controller.messages[index],
                      generating: controller.generating &&
                          index == controller.messages.length - 1,
                    );
                  },
                ),
        ),
        if (controller.errorMessage != null)
          _ErrorBar(
            message: controller.errorMessage!,
            onDismiss: controller.dismissError,
          ),
        _Composer(
          controller: _input,
          generating: controller.generating,
          enabled: controller.status.isReady,
          hasMessages: controller.messages.isNotEmpty,
          onSend: _send,
          onStop: controller.stop,
          onClear: controller.clear,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool showSidebar = _sidebarOpen ?? constraints.maxWidth >= 1000;
        return Row(
          children: <Widget>[
            if (showSidebar)
              SizedBox(
                width: 280,
                child: _SessionSidebar(
                  controller: controller,
                  onClose: () => setState(() => _sidebarOpen = false),
                ),
              ),
            Expanded(child: chat),
          ],
        );
      },
    );
  }

  Future<void> _export() async {
    final ChatController? controller = _controller;
    if (controller == null) {
      return;
    }
    final String? path = await controller.exportCurrentSession();
    if (!mounted) {
      return;
    }
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(
      content: Text(path == null ? '当前没有可导出的会话' : '已导出：$path'),
    ));
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({required this.status, required this.onRetry});

  final LlmStatus status;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (status.isReady) {
      return const SizedBox.shrink();
    }
    final ThemeData theme = Theme.of(context);
    final bool isError = status.kind == LlmStatusKind.modelMissing ||
        status.kind == LlmStatusKind.checksumMismatch ||
        status.kind == LlmStatusKind.error;
    final Color background = isError
        ? theme.colorScheme.errorContainer
        : theme.colorScheme.surfaceContainerHigh;
    final Color foreground = isError
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onSurfaceVariant;
    return Container(
      color: background,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: <Widget>[
          if (status.isBusy)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Icon(
              isError ? Icons.error_outline : Icons.info_outline,
              size: 18,
              color: foreground,
            ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              status.message.isEmpty ? status.kind.label : status.message,
              style: theme.textTheme.bodySmall?.copyWith(color: foreground),
            ),
          ),
          if (!status.isBusy)
            TextButton(
              onPressed: onRetry,
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.forum_outlined,
              size: 44,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: AppSpacing.md),
            Text('开始一段离线对话', style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '模型在本机运行，断网可用；生成过程中可以继续输入，停止后可发送。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, required this.generating});

  final ChatMessage message;
  final bool generating;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool user = message.isUser;
    final bool pending = generating && message.text.isEmpty;
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 680),
        margin: const EdgeInsets.only(bottom: AppSpacing.md),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm + AppSpacing.xs / 2,
        ),
        decoration: BoxDecoration(
          color: user
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: user
                ? Colors.transparent
                : theme.colorScheme.outlineVariant,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (pending)
              Text(
                '正在思考…',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              SelectableText(
                message.text,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
              ),
            if (message.metrics != null) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              _MetricsLine(metrics: message.metrics!),
            ],
          ],
        ),
      ),
    );
  }
}

class _MetricsLine extends StatelessWidget {
  const _MetricsLine({required this.metrics});

  final LlmMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String firstToken =
        metrics.firstTokenMs == null ? '—' : '${metrics.firstTokenMs} ms';
    return Text(
      '首字 $firstToken · ${metrics.tokensPerSecond.toStringAsFixed(1)} tok/s · '
      '${metrics.tokenCount} tokens',
      style: theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class _ErrorBar extends StatelessWidget {
  const _ErrorBar({required this.message, required this.onDismiss});

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.errorContainer,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.warning_amber_outlined,
            size: 18,
            color: theme.colorScheme.onErrorContainer,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
          IconButton(
            onPressed: onDismiss,
            icon: const Icon(Icons.close, size: 18),
            tooltip: '关闭提示',
          ),
        ],
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.generating,
    required this.enabled,
    required this.hasMessages,
    required this.onSend,
    required this.onStop,
    required this.onClear,
  });

  final TextEditingController controller;
  final bool generating;
  final bool enabled;
  final bool hasMessages;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: TextField(
                  key: const Key('chat-input'),
                  controller: controller,
                  minLines: 1,
                  maxLines: 5,
                  enabled: enabled,
                  decoration: InputDecoration(
                    hintText: generating
                        ? '生成中，可继续输入；停止后可发送'
                        : '输入消息，Enter 换行、点击发送',
                    filled: true,
                    fillColor: theme.colorScheme.surfaceContainerLow,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              if (generating)
                IconButton.filledTonal(
                  key: const Key('chat-stop'),
                  onPressed: onStop,
                  icon: const Icon(Icons.stop_circle_outlined),
                  tooltip: '停止生成',
                )
              else
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (
                    BuildContext context,
                    TextEditingValue value,
                    Widget? child,
                  ) {
                    final bool canSend =
                        enabled && value.text.trim().isNotEmpty;
                    return IconButton.filled(
                      key: const Key('chat-send'),
                      onPressed: canSend ? onSend : null,
                      icon: const Icon(Icons.send),
                      tooltip: '发送',
                    );
                  },
                ),
            ],
          ),
          Row(
            children: <Widget>[
              TextButton.icon(
                key: const Key('chat-clear'),
                onPressed: hasMessages ? onClear : null,
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('清空'),
              ),
              const Spacer(),
              Text(
                '本地推理 · 数据不出设备',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 顶部栏：模型选择、新建会话、导出、侧栏开关。
class _ChatTopBar extends StatelessWidget {
  const _ChatTopBar({
    required this.controller,
    required this.sidebarOpen,
    required this.onToggleSidebar,
    required this.onExport,
  });

  final ChatController controller;
  final bool sidebarOpen;
  final VoidCallback onToggleSidebar;
  final VoidCallback onExport;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<ModelInfo> models = controller.availableModels;
    final String? currentId = controller.currentModelId;
    final bool canSwitch = !controller.generating && !controller.switching;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            key: const Key('chat-sidebar-toggle'),
            onPressed: onToggleSidebar,
            icon: Icon(sidebarOpen ? Icons.menu_open : Icons.menu),
            tooltip: sidebarOpen ? '收起会话列表' : '展开会话列表',
          ),
          const SizedBox(width: AppSpacing.xs),
          if (models.isNotEmpty)
            Flexible(
              child: DropdownButton<String>(
                key: const Key('chat-model-select'),
                value: models.any((ModelInfo m) => m.id == currentId)
                    ? currentId
                    : null,
                hint: Text(controller.currentModelLabel),
                isDense: true,
                underline: const SizedBox.shrink(),
                onChanged: canSwitch
                    ? (String? id) {
                        if (id != null) {
                          unawaited(controller.switchModel(id));
                        }
                      }
                    : null,
                items: models
                    .map((ModelInfo model) => DropdownMenuItem<String>(
                          value: model.id,
                          child: Text(
                            '${model.displayName}'
                            '${model.quantization.isEmpty ? '' : ' · ${model.quantization}'}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ))
                    .toList(),
              ),
            )
          else
            Text(
              controller.currentModelLabel,
              style: theme.textTheme.bodyMedium,
            ),
          if (controller.switching) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text('切换中…', style: theme.textTheme.labelSmall),
          ],
          const Spacer(),
          if (controller.currentSessionId != null)
            IconButton(
              key: const Key('chat-export'),
              onPressed: onExport,
              icon: const Icon(Icons.ios_share),
              tooltip: '导出当前会话',
            ),
          IconButton(
            key: const Key('chat-new-session'),
            onPressed: controller.generating ? null : controller.newSession,
            icon: const Icon(Icons.add_comment_outlined),
            tooltip: '新建会话',
          ),
        ],
      ),
    );
  }
}

/// 会话侧栏：搜索、列表、重命名、删除、清空全部。
class _SessionSidebar extends StatefulWidget {
  const _SessionSidebar({required this.controller, required this.onClose});

  final ChatController controller;
  final VoidCallback onClose;

  @override
  State<_SessionSidebar> createState() => _SessionSidebarState();
}

class _SessionSidebarState extends State<_SessionSidebar> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _time(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  Future<void> _rename(ChatSessionInfo session) async {
    final TextEditingController editing =
        TextEditingController(text: session.title);
    final String? title = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('重命名会话'),
        content: TextField(
          key: const Key('chat-rename-input'),
          controller: editing,
          autofocus: true,
          decoration: const InputDecoration(labelText: '标题'),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('chat-rename-confirm'),
            onPressed: () => Navigator.of(context).pop(editing.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (title != null && title.trim().isNotEmpty) {
      await widget.controller.renameSession(session.id, title);
    }
  }

  Future<void> _delete(ChatSessionInfo session) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除会话'),
        content: Text('删除「${session.title}」及其全部消息？此操作不可撤销。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('chat-delete-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      await widget.controller.deleteSession(session.id);
    }
  }

  Future<void> _clearAll() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('清空全部会话'),
        content: const Text('将删除本机保存的所有会话与消息，无法恢复。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('chat-clear-all-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('全部删除'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      await widget.controller.clearAllSessions();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<ChatSessionInfo> sessions = widget.controller.sessions;
    return Container(
      decoration: BoxDecoration(
        border: Border(
          right: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        color: theme.colorScheme.surfaceContainerLowest,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.xs,
              0,
            ),
            child: Row(
              children: <Widget>[
                Text('会话', style: theme.textTheme.titleSmall),
                const Spacer(),
                IconButton(
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: '收起',
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: TextField(
              key: const Key('chat-search'),
              controller: _search,
              onChanged: (String value) =>
                  unawaited(widget.controller.searchSessions(value)),
              decoration: InputDecoration(
                isDense: true,
                hintText: '搜索标题或内容',
                prefixIcon: const Icon(Icons.search, size: 18),
                filled: true,
                fillColor: theme.colorScheme.surfaceContainerLow,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Expanded(
            child: sessions.isEmpty
                ? Center(
                    child: Text(
                      widget.controller.searchKeyword.isEmpty
                          ? '还没有会话\n发送第一条消息后自动保存'
                          : '没有匹配的会话',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.builder(
                    key: const Key('chat-session-list'),
                    itemCount: sessions.length,
                    itemBuilder: (BuildContext context, int index) {
                      final ChatSessionInfo session = sessions[index];
                      final bool selected =
                          session.id == widget.controller.currentSessionId;
                      return ListTile(
                        dense: true,
                        selected: selected,
                        title: Text(
                          session.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(_time(session.updatedAt)),
                        onTap: () =>
                            unawaited(widget.controller.selectSession(session.id)),
                        trailing: PopupMenuButton<String>(
                          tooltip: '会话操作',
                          onSelected: (String action) {
                            if (action == 'rename') {
                              unawaited(_rename(session));
                            } else if (action == 'delete') {
                              unawaited(_delete(session));
                            }
                          },
                          itemBuilder: (BuildContext context) =>
                              const <PopupMenuEntry<String>>[
                            PopupMenuItem<String>(
                              value: 'rename',
                              child: Text('重命名'),
                            ),
                            PopupMenuItem<String>(
                              value: 'delete',
                              child: Text('删除'),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.xs),
            child: Row(
              children: <Widget>[
                TextButton.icon(
                  key: const Key('chat-new-session-side'),
                  onPressed: widget.controller.newSession,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('新建'),
                ),
                const Spacer(),
                TextButton(
                  key: const Key('chat-clear-all'),
                  onPressed: sessions.isEmpty ? null : _clearAll,
                  child: const Text('清空全部'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
