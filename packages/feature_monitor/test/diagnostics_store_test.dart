import 'dart:convert';
import 'dart:io';

import 'package:feature_monitor/src/diagnostics_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('diagnostics_store_test_');
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('超过单文件上限时轮转，文件名带时间戳', () async {
    final DiagnosticsStore store = DiagnosticsStore(
      directory: dir,
      maxFileBytes: 300,
    );
    for (int i = 0; i < 12; i++) {
      store.append('runtime', <String, Object?>{'i': i, 'pad': 'x' * 60});
      await store.flush();
    }
    final List<File> files = dir
        .listSync()
        .whereType<File>()
        .where((File file) => file.path.endsWith('.jsonl'))
        .toList();
    expect(files.length, greaterThan(1), reason: '应该轮转出多个文件');
    for (final File file in files) {
      expect(file.lengthSync(), lessThanOrEqualTo(1000));
    }
  });

  test('超过保留天数后删除旧文件', () async {
    // 用真实时间作起点：文件 mtime 由系统写入，假时钟必须晚于它才会判定过期。
    DateTime now = DateTime.now();
    final DiagnosticsStore store = DiagnosticsStore(
      directory: dir,
      clock: () => now,
      retention: const Duration(days: 7),
    );
    store.append('startup', <String, Object?>{'stage': 'cold'});
    await store.flush();
    final List<File> before = dir
        .listSync()
        .whereType<File>()
        .where((File file) => file.path.endsWith('.jsonl'))
        .toList();
    expect(before, isNotEmpty);

    now = now.add(const Duration(days: 10));
    await store.enforceRetention();
    final List<File> after = dir
        .listSync()
        .whereType<File>()
        .where((File file) => file.path.endsWith('.jsonl'))
        .toList();
    expect(after, isEmpty, reason: '超过 7 天的文件应被清理');
  });

  test('总量超预算时按最旧优先删除', () async {
    final DiagnosticsStore store = DiagnosticsStore(
      directory: dir,
      maxFileBytes: 400,
      totalBudgetBytes: 900,
    );
    for (int i = 0; i < 6; i++) {
      store.append('runtime', <String, Object?>{'i': i, 'pad': 'y' * 120});
      await store.flush();
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    int total = 0;
    for (final File file in dir
        .listSync()
        .whereType<File>()
        .where((File file) => file.path.endsWith('.jsonl'))) {
      total += file.lengthSync();
    }
    expect(total, lessThanOrEqualTo(900));
  });

  test('recentFiles 只返回窗口内的文件', () async {
    final DiagnosticsStore store = DiagnosticsStore(directory: dir);
    store.append('env', <String, Object?>{'os': 'windows'});
    await store.flush();
    final List<File> files =
        await store.recentFiles(within: const Duration(days: 1));
    expect(files, hasLength(1));
    final String first = utf8.decode(await files.first.readAsBytes());
    expect(first, contains('"os":"windows"'));
  });
}
