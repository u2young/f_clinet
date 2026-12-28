import 'dart:async';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:flutter/foundation.dart';

import 'data/chat_archive.dart';

/// 一条对话消息。
enum ChatRole { user, assistant }

class ChatMessage {
  ChatMessage.user(this.text)
      : role = ChatRole.user,
        metrics = null;

  ChatMessage.assistant([this.text = ''])
      : role = ChatRole.assistant,
        metrics = null;

  final ChatRole role;
  String text;

  /// 仅助手消息在生成结束后有值。
  LlmMetrics? metrics;

  bool get isUser => role == ChatRole.user;
}

/// 对话页状态机。
///
/// 依赖契约层的 [LlmService] / [ModelCatalog] 与平台层的配置/路径：
/// - service 为 null → "未启用"降级；
/// - catalog 为 null → 隐藏模型选择器；
/// - paths/archive 不可用 → 只在内存里对话（不落库）。
class ChatController extends ChangeNotifier {
  ChatController({
    required this.service,
    required this.config,
    this.catalog,
    this.paths,
  });

  final LlmService? service;
  final AppConfigStore? config;

  /// 取不到模型目录时隐藏切换入口。
  final ModelCatalog? catalog;

  /// 为 null 时不做会话存档（测试或裁剪场景）。
  final AppPaths? paths;

  final List<ChatMessage> messages = <ChatMessage>[];
  List<ChatSessionInfo> sessions = <ChatSessionInfo>[];

  LlmStatus status = const LlmStatus(LlmStatusKind.idle);
  LlmParameters parameters = const LlmParameters();
  ModelSwitchState switchState = const ModelSwitchState();
  bool generating = false;
  String? errorMessage;
  String? currentSessionId;
  String? currentModelId;
  String searchKeyword = '';

  ChatArchive? archive;
  StreamSubscription<LlmStatus>? _statusSubscription;
  StreamSubscription<ModelSwitchState>? _switchSubscription;
  StreamSubscription<LlmStreamEvent>? _generationSubscription;
  bool _disposed = false;
  String? _assistantRowId;
  DateTime _lastPersist = DateTime.fromMillisecondsSinceEpoch(0);

  bool get canGenerate => service != null && status.isReady && !generating;

  bool get switching => catalog?.switchState.isBusy ?? false;

  List<ModelInfo> get availableModels =>
      catalog?.models ?? const <ModelInfo>[];

  String get currentModelLabel {
    final String? id = currentModelId ?? catalog?.current?.id;
    if (id == null) {
      return '未选择模型';
    }
    for (final ModelInfo info in availableModels) {
      if (info.id == id) {
        return info.displayName;
      }
    }
    return id;
  }

  /// 页面首次挂载时调用：打开存档、订阅状态、加载参数、触发模型校验。
  Future<void> init() async {
    await loadParameters();
    await _openArchive();
    await _refreshSessions();
    final LlmService? llm = service;
    if (llm == null) {
      _notify();
      return;
    }
    status = llm.status;
    _statusSubscription = llm.statusChanges.listen((LlmStatus next) {
      status = next;
      _notify();
    });
    final ModelCatalog? models = catalog;
    if (models != null) {
      switchState = models.switchState;
      _switchSubscription = models.switchChanges.listen((ModelSwitchState next) {
        switchState = next;
        if (next.phase == ModelSwitchPhase.ready) {
          currentModelId = next.targetId ?? currentModelId;
        }
        _notify();
      });
      currentModelId ??= models.current?.id;
    }
    await llm.initialize();
    currentModelId ??= catalog?.current?.id;
    _notify();
  }

  /// 从配置里重新读取参数；设置页保存后下一轮发送即生效。
  Future<void> loadParameters() async {
    final AppConfigStore? store = config;
    if (store == null) {
      return;
    }
    final Map<String, Object?>? raw =
        await store.get<Map<String, Object?>>(LlmParameters.storageKey);
    if (raw != null) {
      parameters = LlmParameters.fromJson(raw);
    }
  }

  // ---------------------------------------------------------------------------
  // 会话存档
  // ---------------------------------------------------------------------------

  Future<void> _openArchive() async {
    final AppPaths? appPaths = paths;
    if (appPaths == null || archive != null) {
      return;
    }
    try {
      archive = await ChatArchive.open(
        File(joinPath(appPaths.rootDir, 'chat.sqlite')),
      );
    } on Object catch (error) {
      AppLogger.current?.error('打开会话存档失败', tag: 'chat', error: error);
    }
  }

  Future<void> _refreshSessions() async {
    final ChatArchive? store = archive;
    if (store == null) {
      return;
    }
    try {
      sessions = await store.listSessions(query: searchKeyword);
    } on Object catch (error) {
      AppLogger.current?.error('读取会话列表失败', tag: 'chat', error: error);
    }
    _notify();
  }

  Future<void> searchSessions(String keyword) async {
    searchKeyword = keyword;
    await _refreshSessions();
  }

  /// 打开一条历史会话。
  Future<void> selectSession(String id) async {
    final ChatArchive? store = archive;
    if (store == null || generating) {
      return;
    }
    currentSessionId = id;
    messages.clear();
    try {
      final List<ChatMessageRecord> records = await store.loadMessages(id);
      messages.addAll(records.map(_toMessage));
      for (final ChatSessionInfo session in sessions) {
        if (session.id == id && session.modelId.isNotEmpty) {
          currentModelId = session.modelId;
        }
      }
    } on Object catch (error) {
      errorMessage = '读取会话失败：$error';
    }
    _notify();
  }

  /// 新建会话（不落库，等第一条消息再创建，避免空会话堆积）。
  Future<void> newSession() async {
    if (generating) {
      return;
    }
    currentSessionId = null;
    messages.clear();
    errorMessage = null;
    _notify();
  }

  Future<void> renameSession(String id, String title) async {
    final ChatArchive? store = archive;
    if (store == null) {
      return;
    }
    await store.renameSession(id, title);
    await _refreshSessions();
  }

  Future<void> deleteSession(String id) async {
    final ChatArchive? store = archive;
    if (store == null || generating) {
      return;
    }
    await store.deleteSession(id);
    if (currentSessionId == id) {
      currentSessionId = null;
      messages.clear();
    }
    await _refreshSessions();
  }

  Future<void> clearAllSessions() async {
    final ChatArchive? store = archive;
    if (store == null || generating) {
      return;
    }
    await store.clearAll();
    currentSessionId = null;
    messages.clear();
    await _refreshSessions();
  }

  /// 导出当前会话为 Markdown；返回文件路径，失败返回 null。
  Future<String?> exportCurrentSession() async {
    final ChatArchive? store = archive;
    final AppPaths? appPaths = paths;
    final String? id = currentSessionId;
    if (store == null || appPaths == null || id == null) {
      return null;
    }
    try {
      return await store.exportSession(
        id,
        exportDir: Directory(joinPath(appPaths.rootDir, 'exports')),
      );
    } on Object catch (error) {
      errorMessage = '导出失败：$error';
      _notify();
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // 模型切换
  // ---------------------------------------------------------------------------

  Future<void> switchModel(String id) async {
    final ModelCatalog? models = catalog;
    if (models == null || generating || id == currentModelId) {
      return;
    }
    final bool ok = await models.switchTo(id);
    if (ok) {
      currentModelId = id;
      final String? sessionId = currentSessionId;
      final ChatArchive? store = archive;
      if (sessionId != null && store != null) {
        await store.touchSession(sessionId, modelId: id);
      }
      errorMessage = null;
    } else {
      errorMessage = models.switchState.message.isEmpty
          ? '模型切换失败'
          : models.switchState.message;
    }
    _notify();
  }

  // ---------------------------------------------------------------------------
  // 生成
  // ---------------------------------------------------------------------------

  /// 发送一条消息；返回的 Future 在整轮流结束后完成。
  Future<void> send(String input) async {
    final String prompt = input.trim();
    final LlmService? llm = service;
    if (prompt.isEmpty || llm == null || generating || !status.isReady) {
      return;
    }
    await loadParameters();
    errorMessage = null;
    final String? sessionId = await _ensureSession(prompt);
    messages.add(ChatMessage.user(prompt));
    final ChatMessage reply = ChatMessage.assistant();
    messages.add(reply);
    generating = true;
    _notify();

    final ChatArchive? store = archive;
    if (sessionId != null && store != null) {
      try {
        await store.appendMessage(
          sessionId: sessionId,
          role: 'user',
          text: prompt,
        );
        _assistantRowId = await store.appendMessage(
          sessionId: sessionId,
          role: 'assistant',
          text: '',
        );
        await _refreshSessions();
      } on Object catch (error) {
        AppLogger.current?.error('写入会话失败', tag: 'chat', error: error);
      }
    }

    final Completer<void> done = Completer<void>();
    _generationSubscription = llm
        .generate(prompt: prompt, parameters: parameters)
        .listen(
      (LlmStreamEvent event) {
        switch (event) {
          case LlmTokenEvent():
            reply.text += event.token;
            unawaited(_persistStreaming(reply.text));
            _notify();
          case LlmDoneEvent():
            reply.metrics = event.metrics;
            _logMetrics(event.metrics);
            unawaited(_finishAssistant(reply.metrics));
          case LlmErrorEvent():
            if (event.error == AppError.generationCancelled) {
              errorMessage = '已停止生成';
            } else {
              errorMessage = '${event.error.code} ${event.error.message}'
                  '${event.detail == null ? '' : '：${event.detail}'}';
              AppLogger.current?.error(
                '生成失败：${event.error.code}',
                tag: 'chat',
                error: event.detail,
              );
            }
            unawaited(_finishAssistant(null));
        }
      },
      onError: (Object error) {
        errorMessage = '生成失败：$error';
        AppLogger.current?.error('生成流异常', tag: 'chat', error: error);
        generating = false;
        unawaited(_finishAssistant(null));
        if (!done.isCompleted) {
          done.complete();
        }
        _notify();
      },
      onDone: () {
        generating = false;
        if (!done.isCompleted) {
          done.complete();
        }
        _notify();
      },
      cancelOnError: true,
    );
    await done.future;
  }

  /// 停止当前生成；未在生成时是空操作。
  void stop() {
    final LlmService? llm = service;
    if (llm == null || !generating) {
      return;
    }
    unawaited(llm.cancel());
  }

  /// 清空当前视图：新建一条空白会话，历史仍可在侧栏找回。
  void clear() {
    messages.clear();
    currentSessionId = null;
    errorMessage = null;
    _notify();
  }

  void dismissError() {
    errorMessage = null;
    _notify();
  }

  Future<String?> _ensureSession(String prompt) async {
    final ChatArchive? store = archive;
    if (store == null) {
      return null;
    }
    final String? existing = currentSessionId;
    if (existing != null) {
      return existing;
    }
    final String title =
        prompt.length <= 20 ? prompt : '${prompt.substring(0, 20)}…';
    try {
      final ChatSessionInfo session = await store.createSession(
        title: title,
        modelId: currentModelId ?? '',
      );
      currentSessionId = session.id;
      sessions.insert(0, session);
      return session.id;
    } on Object catch (error) {
      AppLogger.current?.error('创建会话失败', tag: 'chat', error: error);
      return null;
    }
  }

  Future<void> _persistStreaming(String text) async {
    final String? rowId = _assistantRowId;
    final ChatArchive? store = archive;
    if (rowId == null || store == null) {
      return;
    }
    final DateTime now = DateTime.now();
    if (now.difference(_lastPersist).inMilliseconds < 600) {
      return;
    }
    _lastPersist = now;
    try {
      await store.updateMessageText(rowId, text);
    } on Object {
      // 流式落库失败不打断生成，收尾时会再写一次。
    }
  }

  Future<void> _finishAssistant(LlmMetrics? metrics) async {
    final String? rowId = _assistantRowId;
    final ChatArchive? store = archive;
    _assistantRowId = null;
    if (rowId == null || store == null) {
      return;
    }
    try {
      await store.finishMessage(rowId, metrics: metrics);
      await _refreshSessions();
    } on Object catch (error) {
      AppLogger.current?.error('收尾写入失败', tag: 'chat', error: error);
    }
  }

  ChatMessage _toMessage(ChatMessageRecord record) {
    final ChatMessage message = record.isUser
        ? ChatMessage.user(record.text)
        : ChatMessage.assistant(record.text);
    message.metrics = record.metrics;
    return message;
  }

  void _logMetrics(LlmMetrics metrics) {
    AppLogger.current?.info(
      '本轮完成：首字 ${metrics.firstTokenMs ?? -1}ms，'
      '${metrics.tokensPerSecond.toStringAsFixed(1)} tok/s，'
      '${metrics.tokenCount} tokens，总耗时 ${metrics.totalMs}ms',
      tag: 'chat',
    );
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_statusSubscription?.cancel());
    unawaited(_switchSubscription?.cancel());
    unawaited(_generationSubscription?.cancel());
    unawaited(archive?.close());
    super.dispose();
  }
}
