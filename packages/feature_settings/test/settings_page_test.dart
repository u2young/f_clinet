import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:core_ui/core_ui.dart';
import 'package:feature_settings/src/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late AppConfigStore config;
  late AppPaths paths;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('settings_test_');
    paths = AppPaths(appName: 'f_clinet_test', rootDir: tempDir.path);
    config = AppConfigStore(File(paths.configFile));
  });

  tearDown(() async {
    if (!await tempDir.exists()) {
      return;
    }
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows 偶发文件句柄延迟释放，测试清理失败不影响断言结果。
    }
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    // 默认 800x600 放不下参数卡，放大视口避免测试点击被裁掉。
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ServiceRegistry registry = ServiceRegistry();
    registry.register<AppConfigStore>(config);
    registry.register<AppPaths>(paths);
    await tester.pumpWidget(
      AppScope(
        registry: registry,
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('没有推理模块时展示未启用，模型目录可见', (WidgetTester tester) async {
    await pumpSettings(tester);
    expect(find.textContaining('未启用'), findsOneWidget);
    expect(find.text(paths.modelsDir), findsOneWidget);
  });

  testWidgets('调整参数后保存会写入配置文件', (WidgetTester tester) async {
    await pumpSettings(tester);
    expect(tester.widget<FilledButton>(find.byKey(const Key('settings-save'))).onPressed,
        isNull);

    await tester.drag(
      find.byKey(const Key('settings-temperature')),
      const Offset(80, 0),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byKey(const Key('settings-save'))).onPressed,
        isNotNull);

    await tester.ensureVisible(find.byKey(const Key('settings-save')));
    await tester.tap(find.byKey(const Key('settings-save')));
    // 保存是真实文件写入，等待 I/O 完成。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    final Map<String, Object?>? saved =
        await config.get<Map<String, Object?>>(LlmParameters.storageKey);
    expect(saved, isNotNull);
    expect(saved!['temperature'], isNot(0.7));
  });
}
