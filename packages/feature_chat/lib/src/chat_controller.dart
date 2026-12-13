import 'dart:async';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:flutter/foundation.dart';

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
/// 只依赖契约层的 [LlmService] 与平台层的配置/日志：
/// service 为 null 时进入"未启用"降级，不抛错、不阻塞输入区渲染。
class ChatController extends ChangeNotifier {
  ChatController({required this.service, required this.config});

  /// 取不到推理能力时为 null（能力模块被裁剪）。
  final LlmService? service;

  /// 读取生成参数；为 null 时使用默认值。
  final AppConfigStore? config;

  final List<ChatMessage> messages = <ChatMessage>[];

  LlmStatus status = const LlmStatus(LlmStatusKind.idle);
  LlmParameters parameters = const LlmParameters();
  bool generating = false;
  String? errorMessage;

  StreamSubscription<LlmStatus>? _statusSubscription;
  StreamSubscription<LlmStreamEvent>? _generationSubscription;
  bool _disposed = false;

  bool get canGenerate => service != null && status.isReady && !generating;

  /// 页面首次挂载时调用：订阅状态、加载参数、触发模型校验。
  Future<void> init() async {
    await loadParameters();
    final LlmService? llm = service;
    if (llm == null) {
      return;
    }
    status = llm.status;
    _statusSubscription = llm.statusChanges.listen((LlmStatus next) {
      status = next;
      _notify();
    });
    await llm.initialize();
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

  /// 发送一条消息；返回的 Future 在整轮流结束后完成。
  Future<void> send(String input) async {
    final String prompt = input.trim();
    final LlmService? llm = service;
    if (prompt.isEmpty || llm == null || generating || !status.isReady) {
      return;
    }
    await loadParameters();
    errorMessage = null;
    messages.add(ChatMessage.user(prompt));
    final ChatMessage reply = ChatMessage.assistant();
    messages.add(reply);
    generating = true;
    _notify();

    final Completer<void> done = Completer<void>();
    _generationSubscription = llm
        .generate(
          prompt: prompt,
          parameters: parameters,
        )
        .listen(
      (LlmStreamEvent event) {
        switch (event) {
          case LlmTokenEvent():
            reply.text += event.token;
            _notify();
          case LlmDoneEvent():
            reply.metrics = event.metrics;
            _logMetrics(event.metrics);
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
        }
      },
      onError: (Object error) {
        errorMessage = '生成失败：$error';
        AppLogger.current?.error('生成流异常', tag: 'chat', error: error);
        generating = false;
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

  /// 清空当前会话（不落盘，P3 不做历史持久化）。
  void clear() {
    messages.clear();
    errorMessage = null;
    _notify();
  }

  void dismissError() {
    errorMessage = null;
    _notify();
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
    unawaited(_generationSubscription?.cancel());
    super.dispose();
  }
}
