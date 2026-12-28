import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:feature_chat/src/data/chat_archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late File dbFile;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('chat_archive_test_');
    dbFile = File(p.join(dir.path, 'chat.sqlite'));
  });

  tearDown(() async {
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // 句柄未释放时忽略清理失败。
      }
    }
  });

  test('会话与消息持久化：重开数据库仍可读，指标保留', () async {
    ChatArchive archive = await ChatArchive.open(dbFile);
    final ChatSessionInfo session = await archive.createSession(
      title: '测试会话',
      modelId: 'qwen2.5-0.5b-instruct-q4_k_m',
    );
    await archive.appendMessage(
      sessionId: session.id,
      role: 'user',
      text: '你好',
    );
    await archive.appendMessage(
      sessionId: session.id,
      role: 'assistant',
      text: '你好，我是本地助手。',
      metrics: const LlmMetrics(firstTokenMs: 120, totalMs: 800, tokenCount: 8),
    );
    await archive.close();

    archive = await ChatArchive.open(dbFile);
    final List<ChatSessionInfo> sessions = await archive.listSessions();
    expect(sessions.length, 1);
    expect(sessions.single.title, '测试会话');
    expect(sessions.single.modelId, 'qwen2.5-0.5b-instruct-q4_k_m');

    final List<ChatMessageRecord> messages =
        await archive.loadMessages(session.id);
    expect(messages.length, 2);
    expect(messages.last.metrics?.tokenCount, 8);
    expect(messages.last.metrics?.firstTokenMs, 120);
    await archive.close();
  });

  test('重命名、搜索（标题/内容）、删除级联', () async {
    final ChatArchive archive = await ChatArchive.open(dbFile);
    final ChatSessionInfo first =
        await archive.createSession(title: '第一条', modelId: 'm1');
    final ChatSessionInfo second =
        await archive.createSession(title: '第二条', modelId: 'm2');
    await archive.appendMessage(
      sessionId: second.id,
      role: 'user',
      text: '请解释一下量子纠缠',
    );

    await archive.renameSession(first.id, '改名后的会话');
    final List<ChatSessionInfo> renamed = await archive.listSessions();
    expect(
      renamed.firstWhere((ChatSessionInfo s) => s.id == first.id).title,
      '改名后的会话',
    );

    final List<ChatSessionInfo> byContent =
        await archive.listSessions(query: '量子');
    expect(byContent.map((ChatSessionInfo s) => s.id), contains(second.id));
    expect(byContent.map((ChatSessionInfo s) => s.id), isNot(contains(first.id)));

    final List<ChatSessionInfo> byTitle =
        await archive.listSessions(query: '改名');
    expect(byTitle.single.id, first.id);

    await archive.deleteSession(second.id);
    expect(await archive.loadMessages(second.id), isEmpty);
    expect((await archive.listSessions()).length, 1);
    await archive.close();
  });

  test('导出 Markdown：含角色、时间、指标', () async {
    final ChatArchive archive = await ChatArchive.open(dbFile);
    final ChatSessionInfo session =
        await archive.createSession(title: '导出:测试/会话', modelId: 'm');
    await archive.appendMessage(
      sessionId: session.id,
      role: 'user',
      text: '你好',
    );
    await archive.appendMessage(
      sessionId: session.id,
      role: 'assistant',
      text: '你好呀',
      metrics: const LlmMetrics(firstTokenMs: 90, totalMs: 700, tokenCount: 6),
    );
    final String path = await archive.exportSession(
      session.id,
      exportDir: Directory(p.join(dir.path, 'exports')),
    );
    final File file = File(path);
    expect(file.existsSync(), isTrue);
    final String content = await file.readAsString();
    expect(content, contains('# 导出:测试/会话'));
    expect(content, contains('## 用户'));
    expect(content, contains('## 助手'));
    expect(content, contains('你好呀'));
    expect(content, contains('90 ms'));
    expect(content, contains('6 tokens'));
    await archive.close();
  });

  test('列表按最近更新时间排序，新增消息会后移旧会话', () async {
    final ChatArchive archive = await ChatArchive.open(dbFile);
    final ChatSessionInfo older =
        await archive.createSession(title: '较早', modelId: 'm');
    final ChatSessionInfo newer =
        await archive.createSession(title: '较新', modelId: 'm');
    expect((await archive.listSessions()).first.id, newer.id);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await archive.appendMessage(
      sessionId: older.id,
      role: 'user',
      text: '新消息',
    );
    expect((await archive.listSessions()).first.id, older.id);
    await archive.close();
  });

  test('清空全部：会话与消息都归零', () async {
    final ChatArchive archive = await ChatArchive.open(dbFile);
    final ChatSessionInfo session =
        await archive.createSession(title: '待清空', modelId: 'm');
    await archive.appendMessage(
      sessionId: session.id,
      role: 'user',
      text: 'hi',
    );
    await archive.clearAll();
    expect(await archive.listSessions(), isEmpty);
    expect(await archive.loadMessages(session.id), isEmpty);
    await archive.close();
  });
}
