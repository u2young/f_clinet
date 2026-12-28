import 'dart:convert';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import 'chat_database.dart';

/// 一条会话的只读视图。
class ChatSessionInfo {
  const ChatSessionInfo({
    required this.id,
    required this.title,
    required this.modelId,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String modelId;
  final DateTime createdAt;
  final DateTime updatedAt;
}

/// 一条消息的只读视图。
class ChatMessageRecord {
  const ChatMessageRecord({
    required this.id,
    required this.sessionId,
    required this.role,
    required this.text,
    required this.createdAt,
    this.metrics,
  });

  final String id;
  final String sessionId;
  final String role;
  final String text;
  final DateTime createdAt;
  final LlmMetrics? metrics;

  bool get isUser => role == 'user';
}

/// 会话存档：drift + sqlite 的唯一入口。
///
/// 与诊断日志（JSONL 遥测）完全分离：这里存的是用户数据，
/// 可被用户重命名、删除、导出。
class ChatArchive {
  ChatArchive(this._db);

  final ChatDatabase _db;

  static Future<ChatArchive> open(File file) async {
    await file.parent.create(recursive: true);
    return ChatArchive(ChatDatabase.open(file));
  }

  Future<void> close() => _db.close();

  // ---------------------------------------------------------------------------
  // 会话
  // ---------------------------------------------------------------------------

  Future<List<ChatSessionInfo>> listSessions({String? query}) async {
    final String keyword = (query ?? '').trim();
    Set<String>? matched;
    if (keyword.isNotEmpty) {
      matched = <String>{};
      final List<Message> hits = await (_db.select(_db.messages)
            ..where((Messages t) => t.content.like('%$keyword%')))
          .get();
      matched.addAll(hits.map((Message m) => m.sessionId));
      final List<Session> titled = await (_db.select(_db.sessions)
            ..where((Sessions t) => t.title.like('%$keyword%')))
          .get();
      matched.addAll(titled.map((Session s) => s.id));
      if (matched.isEmpty) {
        return <ChatSessionInfo>[];
      }
    }
    final SimpleSelectStatement<$SessionsTable, Session> selectSessions =
        _db.select(_db.sessions)
          ..orderBy(<OrderClauseGenerator<$SessionsTable>>[
            ($SessionsTable t) => OrderingTerm(
                  expression: t.pinned,
                  mode: OrderingMode.desc,
                ),
            ($SessionsTable t) => OrderingTerm(
                  expression: t.updatedAt,
                  mode: OrderingMode.desc,
                ),
          ]);
    if (matched != null) {
      selectSessions.where((Sessions t) => t.id.isIn(matched!));
    }
    final List<Session> rows = await selectSessions.get();
    return rows.map(_toInfo).toList();
  }

  Future<ChatSessionInfo> createSession({
    required String title,
    String modelId = '',
    DateTime? now,
  }) async {
    final DateTime at = now ?? DateTime.now();
    final Session row = Session(
      id: _newId('s', at),
      title: title.trim().isEmpty ? '新会话' : title.trim(),
      modelId: modelId,
      createdAt: at.millisecondsSinceEpoch,
      updatedAt: at.millisecondsSinceEpoch,
      pinned: false,
    );
    await _db.into(_db.sessions).insert(row);
    return _toInfo(row);
  }

  Future<void> renameSession(String id, String title) async {
    final String trimmed = title.trim();
    if (trimmed.isEmpty) {
      return;
    }
    await (_db.update(_db.sessions)..where((Sessions t) => t.id.equals(id)))
        .write(SessionsCompanion(title: Value<String>(trimmed)));
  }

  Future<void> deleteSession(String id) async {
    await (_db.delete(_db.sessions)..where((Sessions t) => t.id.equals(id))).go();
  }

  Future<void> clearAll() async {
    await _db.delete(_db.messages).go();
    await _db.delete(_db.sessions).go();
  }

  Future<void> touchSession(String id, {String? modelId, DateTime? now}) async {
    final DateTime at = now ?? DateTime.now();
    await (_db.update(_db.sessions)..where((Sessions t) => t.id.equals(id))).write(
      SessionsCompanion(
        updatedAt: Value<int>(at.millisecondsSinceEpoch),
        modelId: modelId == null ? const Value<String>.absent() : Value<String>(modelId),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 消息
  // ---------------------------------------------------------------------------

  Future<List<ChatMessageRecord>> loadMessages(String sessionId) async {
    final List<Message> rows = await (_db.select(_db.messages)
          ..where((Messages t) => t.sessionId.equals(sessionId))
          ..orderBy(<OrderClauseGenerator<$MessagesTable>>[
            ($MessagesTable t) => OrderingTerm(
                  expression: t.createdAt,
                  mode: OrderingMode.asc,
                ),
          ]))
        .get();
    return rows.map(_toRecord).toList();
  }

  Future<String> appendMessage({
    required String sessionId,
    required String role,
    required String text,
    LlmMetrics? metrics,
    DateTime? now,
  }) async {
    final DateTime at = now ?? DateTime.now();
    final String id = _newId('m', at);
    await _db.into(_db.messages).insert(MessagesCompanion.insert(
          id: id,
          sessionId: sessionId,
          role: role,
          content: text,
          metricsJson: Value<String?>(metrics == null ? null : _encodeMetrics(metrics)),
          createdAt: at.millisecondsSinceEpoch,
        ));
    await touchSession(sessionId, now: at);
    return id;
  }

  /// 流式过程中的增量更新（由调用方节流）。
  Future<void> updateMessageText(String id, String text) async {
    await (_db.update(_db.messages)..where((Messages t) => t.id.equals(id)))
        .write(MessagesCompanion(content: Value<String>(text)));
  }

  Future<void> finishMessage(String id, {LlmMetrics? metrics}) async {
    await (_db.update(_db.messages)..where((Messages t) => t.id.equals(id))).write(
      MessagesCompanion(
        metricsJson: Value<String?>(metrics == null ? null : _encodeMetrics(metrics)),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 导出
  // ---------------------------------------------------------------------------

  /// 导出单会话为 Markdown，返回文件路径。
  Future<String> exportSession(
    String sessionId, {
    required Directory exportDir,
  }) async {
    final ChatSessionInfo? session =
        (await listSessions()).where((ChatSessionInfo s) => s.id == sessionId).firstOrNull;
    if (session == null) {
      throw const AppException(AppError.configInvalid, '会话不存在');
    }
    final List<ChatMessageRecord> messages = await loadMessages(sessionId);
    final StringBuffer buffer = StringBuffer()
      ..writeln('# ${session.title}')
      ..writeln()
      ..writeln('- 模型：${session.modelId.isEmpty ? '未知' : session.modelId}')
      ..writeln('- 创建：${_formatTime(session.createdAt)}')
      ..writeln('- 导出：${_formatTime(DateTime.now())}')
      ..writeln();
    for (final ChatMessageRecord message in messages) {
      buffer
        ..writeln('## ${message.isUser ? '用户' : '助手'} · ${_formatTime(message.createdAt)}')
        ..writeln()
        ..writeln(message.text.trim().isEmpty ? '（空）' : message.text.trim())
        ..writeln();
      final LlmMetrics? metrics = message.metrics;
      if (metrics != null) {
        buffer
          ..writeln(
            '> 首字 ${metrics.firstTokenMs ?? '—'} ms · '
            '${metrics.tokensPerSecond.toStringAsFixed(1)} tok/s · '
            '${metrics.tokenCount} tokens · 总耗时 ${metrics.totalMs} ms',
          )
          ..writeln();
      }
    }
    await exportDir.create(recursive: true);
    final String safeTitle =
        session.title.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_').trim();
    final File file = File(p.join(
      exportDir.path,
      'chat-${safeTitle.isEmpty ? sessionId : safeTitle}-'
      '${DateTime.now().millisecondsSinceEpoch}.md',
    ));
    await file.writeAsString(buffer.toString(), flush: true);
    return file.path;
  }

  // ---------------------------------------------------------------------------
  // 内部
  // ---------------------------------------------------------------------------

  static ChatSessionInfo _toInfo(Session row) {
    return ChatSessionInfo(
      id: row.id,
      title: row.title,
      modelId: row.modelId,
      createdAt: DateTime.fromMillisecondsSinceEpoch(row.createdAt),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(row.updatedAt),
    );
  }

  static ChatMessageRecord _toRecord(Message row) {
    return ChatMessageRecord(
      id: row.id,
      sessionId: row.sessionId,
      role: row.role,
      text: row.content,
      createdAt: DateTime.fromMillisecondsSinceEpoch(row.createdAt),
      metrics: _decodeMetrics(row.metricsJson),
    );
  }

  static String _newId(String prefix, DateTime at) {
    final int micros = at.microsecondsSinceEpoch;
    final int salt = DateTime.now().microsecondsSinceEpoch % 9973;
    return '$prefix$micros-$salt';
  }

  static String _encodeMetrics(LlmMetrics metrics) {
    return jsonEncode(<String, Object?>{
      'firstTokenMs': metrics.firstTokenMs,
      'totalMs': metrics.totalMs,
      'tokenCount': metrics.tokenCount,
    });
  }

  static LlmMetrics? _decodeMetrics(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) {
        return null;
      }
      final Object? total = decoded['totalMs'];
      final Object? count = decoded['tokenCount'];
      if (total is! num || count is! num) {
        return null;
      }
      final Object? first = decoded['firstTokenMs'];
      return LlmMetrics(
        firstTokenMs: first is num ? first.toInt() : null,
        totalMs: total.toInt(),
        tokenCount: count.toInt(),
      );
    } on FormatException {
      return null;
    }
  }

  static String _formatTime(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }
}
