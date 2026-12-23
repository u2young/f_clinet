import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// JSONL 存储：环形缓冲 + 批量追加 + 轮转 + 保留策略。
///
/// 口径（写入 P7 文档）：
/// * 单文件 5 MB 或 10 分钟轮转，文件名带时间戳；
/// * 总量 ≤ 50 MB 且 ≤ 7 天，按文件修改时间先删；
/// * 缓冲 2 s 或 64 KB 落盘，进程退出时 [close] 会 flush；崩溃最多丢最后 2 s。
class DiagnosticsStore {
  DiagnosticsStore({
    required this.directory,
    DateTime Function()? clock,
    this.maxFileBytes = 5 * 1024 * 1024,
    this.rotateAfter = const Duration(minutes: 10),
    this.totalBudgetBytes = 50 * 1024 * 1024,
    this.retention = const Duration(days: 7),
  }) : _clock = clock ?? DateTime.now;

  final Directory directory;
  final int maxFileBytes;
  final Duration rotateAfter;
  final int totalBudgetBytes;
  final Duration retention;

  final DateTime Function() _clock;
  final Map<String, StringBuffer> _buffers = <String, StringBuffer>{};
  final Map<String, File> _current = <String, File>{};
  final Map<String, DateTime> _openedAt = <String, DateTime>{};
  Future<void> _pending = Future<void>.value();
  Timer? _timer;
  int _bytesWritten = 0;
  bool _closed = false;

  /// 本会话累计写入字节数（面板"自查"用）。
  int get bytesWritten => _bytesWritten;

  /// 追加一条事件；只写内存缓冲，真正落盘在 [flush]。
  void append(String stream, Map<String, Object?> event) {
    if (_closed) {
      return;
    }
    final StringBuffer buffer =
        _buffers.putIfAbsent(stream, () => StringBuffer());
    buffer.write(jsonEncode(event));
    buffer.write('\n');
    if (buffer.length >= 64 * 1024) {
      unawaited(flush());
    } else {
      _timer ??= Timer(const Duration(seconds: 2), () {
        _timer = null;
        unawaited(flush());
      });
    }
  }

  /// 把全部缓冲写入磁盘，并执行一次保留策略。
  Future<void> flush() async {
    if (_closed) {
      return;
    }
    final List<MapEntry<String, String>> pending =
        <MapEntry<String, String>>[];
    for (final MapEntry<String, StringBuffer> entry in _buffers.entries) {
      if (entry.value.isEmpty) {
        continue;
      }
      pending.add(MapEntry<String, String>(entry.key, entry.value.toString()));
      entry.value.clear();
    }
    if (pending.isEmpty) {
      await enforceRetention();
      return;
    }
    _pending = _pending.then((_) async {
      for (final MapEntry<String, String> entry in pending) {
        final File file = await _targetFile(entry.key, entry.value.length);
        try {
          await file.writeAsString(
            entry.value,
            mode: FileMode.append,
            flush: false,
          );
          _bytesWritten += entry.value.length;
        } on FileSystemException {
          // 诊断写失败不能影响业务。
        }
      }
      await enforceRetention();
    });
    await _pending;
  }

  /// 某条流的最近文件（导出用）。
  Future<List<File>> recentFiles({
    Duration within = const Duration(days: 3),
  }) async {
    if (!await directory.exists()) {
      return const <File>[];
    }
    final DateTime threshold = _clock().subtract(within);
    final List<File> files = <File>[];
    await for (final FileSystemEntity entity in directory.list()) {
      if (entity is! File || !entity.path.endsWith('.jsonl')) {
        continue;
      }
      try {
        if ((await entity.stat()).modified.isAfter(threshold)) {
          files.add(entity);
        }
      } on FileSystemException {
        // 忽略读不到的旧文件。
      }
    }
    files.sort((File a, File b) => a.path.compareTo(b.path));
    return files;
  }

  Future<File> _targetFile(String stream, int incoming) async {
    final DateTime now = _clock();
    final File? active = _current[stream];
    if (active != null) {
      final int size = active.existsSync() ? active.lengthSync() : 0;
      final DateTime? openedAt = _openedAt[stream];
      final bool expired =
          openedAt != null && now.difference(openedAt) > rotateAfter;
      if (size + incoming <= maxFileBytes && !expired) {
        return active;
      }
    }
    await directory.create(recursive: true);
    final File file =
        File(p.join(directory.path, '${stream}_${_stamp(now)}.jsonl'));
    _current[stream] = file;
    _openedAt[stream] = now;
    return file;
  }

  String _stamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    String three(int value) => value.toString().padLeft(3, '0');
    return '${time.year}${two(time.month)}${two(time.day)}T'
        '${two(time.hour)}${two(time.minute)}${two(time.second)}'
        '${three(time.millisecond)}';
  }

  /// 保留策略：先删最旧，直到总量 ≤ 预算且不超过保留天数。
  Future<void> enforceRetention() async {
    if (!await directory.exists()) {
      return;
    }
    final List<File> currentFiles =
        _current.values.where((File file) => file.existsSync()).toList();
    final List<MapEntry<File, FileStat>> stats = <MapEntry<File, FileStat>>[];
    await for (final FileSystemEntity entity in directory.list()) {
      if (entity is! File || !entity.path.endsWith('.jsonl')) {
        continue;
      }
      try {
        stats.add(MapEntry<File, FileStat>(entity, await entity.stat()));
      } on FileSystemException {
        // 文件刚好被删除时跳过。
      }
    }
    if (stats.isEmpty) {
      return;
    }
    stats.sort((MapEntry<File, FileStat> a, MapEntry<File, FileStat> b) =>
        a.value.modified.compareTo(b.value.modified));
    final DateTime now = _clock();
    int total = stats.fold<int>(
      0,
      (int sum, MapEntry<File, FileStat> entry) => sum + entry.value.size,
    );
    for (final MapEntry<File, FileStat> entry in stats) {
      final bool expired = now.difference(entry.value.modified) > retention;
      final bool overBudget = total > totalBudgetBytes;
      if (!expired && !overBudget) {
        break;
      }
      final bool isCurrent = currentFiles
          .any((File file) => file.path == entry.key.path);
      if (!expired && isCurrent) {
        // 正在写的文件不在预算内删除，避免刚写入的数据立刻消失。
        continue;
      }
      try {
        await entry.key.delete();
        total -= entry.value.size;
        if (isCurrent) {
          final List<String> streams = _current.entries
              .where((MapEntry<String, File> item) =>
                  item.value.path == entry.key.path)
              .map((MapEntry<String, File> item) => item.key)
              .toList();
          for (final String stream in streams) {
            _current.remove(stream);
            _openedAt.remove(stream);
          }
        }
      } on FileSystemException {
        // 删不掉（被占用）时留到下一轮。
      }
    }
  }

  /// 关闭：取消定时器并 flush。
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _timer?.cancel();
    _timer = null;
    await flush();
    _closed = true;
  }
}
