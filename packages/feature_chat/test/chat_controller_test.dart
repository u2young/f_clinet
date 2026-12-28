import 'dart:async';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:feature_chat/src/chat_controller.dart';
import 'package:feature_chat/src/data/chat_archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 最小可控推理服务：发一个 token，由测试决定何时完成。
class _FakeLlm implements LlmService {
  final LlmStatus _status =
      const LlmStatus(LlmStatusKind.ready, modelName: 'fake');
  StreamController<LlmStreamEvent>? _controller;

  @override
  LlmStatus get status => _status;

  @override
  Stream<LlmStatus> get statusChanges => const Stream<LlmStatus>.empty();

  @override
  Future<void> initialize() async {}

  @override
  Stream<LlmStreamEvent> generate({
    required String prompt,
    String? systemPrompt,
    LlmParameters parameters = const LlmParameters(),
  }) {
    final StreamController<LlmStreamEvent> controller =
        StreamController<LlmStreamEvent>();
    _controller = controller;
    controller.add(const LlmTokenEvent('你'));
    return controller.stream;
  }

  void finish({LlmMetrics? metrics}) {
    final StreamController<LlmStreamEvent>? controller = _controller;
    if (controller == null) {
      return;
    }
    controller.add(LlmDoneEvent(
      metrics ??
          const LlmMetrics(firstTokenMs: 50, totalMs: 300, tokenCount: 1),
    ));
    unawaited(controller.close());
  }

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('chat_controller_test_');
  });

  tearDown(() async {
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // 句柄未释放时忽略。
      }
    }
  });

  Future<ChatController> boot(_FakeLlm llm) async {
    final ChatController controller = ChatController(
      service: llm,
      config: AppConfigStore(File(p.join(dir.path, 'config.json'))),
      paths: AppPaths(appName: 'test', rootDir: dir.path),
    );
    await controller.init();
    return controller;
  }

  test('发送后自动落库；重建控制器（模拟重启）仍能读回', () async {
    final _FakeLlm llm = _FakeLlm();
    ChatController controller = await boot(llm);

    final Future<void> sending = controller.send('你好');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    llm.finish();
    await sending;

    expect(controller.sessions.length, 1);
    expect(controller.currentSessionId, isNotNull);

    // 模拟强杀后重启：关闭后重新打开同一个 DB。
    final String sessionId = controller.currentSessionId!;
    controller.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final ChatArchive archive = await ChatArchive.open(
      File(p.join(dir.path, 'chat.sqlite')),
    );
    final List<ChatMessageRecord> messages =
        await archive.loadMessages(sessionId);
    expect(messages.length, 2);
    expect(messages.first.role, 'user');
    expect(messages.first.text, '你好');
    expect(messages.last.role, 'assistant');
    expect(messages.last.text, '你');
    expect(messages.last.metrics?.tokenCount, 1);
    await archive.close();

    controller = await boot(_FakeLlm());
    expect(controller.sessions.length, 1);
    await controller.selectSession(sessionId);
    expect(controller.messages.length, 2);
    expect(controller.messages.last.metrics?.totalMs, 300);
    controller.dispose();
  });

  test('停止生成时保留已产出的部分内容并落库', () async {
    final _FakeLlm llm = _FakeLlm();
    final ChatController controller = await boot(llm);
    final Future<void> sending = controller.send('写一句话');
    await Future<void>.delayed(const Duration(milliseconds: 120));

    controller.stop();
    llm.finish(); // 模拟引擎在被取消后仍收尾
    await sending;

    final ChatArchive archive = await ChatArchive.open(
      File(p.join(dir.path, 'chat.sqlite')),
    );
    final List<ChatMessageRecord> messages =
        await archive.loadMessages(controller.currentSessionId!);
    expect(messages.length, 2);
    expect(messages.last.text, contains('你'));
    await archive.close();
    controller.dispose();
  });
}
