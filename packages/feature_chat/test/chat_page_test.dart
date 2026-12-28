import 'dart:async';
import 'dart:io';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:core_ui/core_ui.dart';
import 'package:feature_chat/src/chat_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 可控的假推理服务：不加载任何原生库。
class FakeLlmService implements LlmService {
  FakeLlmService({this.ready = true});

  final bool ready;
  LlmStatus _status = const LlmStatus(LlmStatusKind.idle);
  final StreamController<LlmStatus> _statusController =
      StreamController<LlmStatus>.broadcast();
  StreamController<LlmStreamEvent>? _generation;
  LlmParameters? lastParameters;

  @override
  LlmStatus get status => _status;

  @override
  Stream<LlmStatus> get statusChanges => _statusController.stream;

  @override
  Future<void> initialize() async {
    _status = ready
        ? const LlmStatus(LlmStatusKind.ready, modelName: 'fake')
        : const LlmStatus(LlmStatusKind.modelMissing, message: '没有模型');
    _statusController.add(_status);
  }

  @override
  Stream<LlmStreamEvent> generate({
    required String prompt,
    String? systemPrompt,
    LlmParameters parameters = const LlmParameters(),
  }) {
    lastParameters = parameters;
    if (!ready) {
      return Stream<LlmStreamEvent>.value(
        const LlmErrorEvent(AppError.modelMissing),
      );
    }
    final StreamController<LlmStreamEvent> controller =
        StreamController<LlmStreamEvent>();
    _generation = controller;
    scheduleMicrotask(() {
      if (!controller.isClosed) {
        controller.add(const LlmTokenEvent('你'));
      }
    });
    return controller.stream;
  }

  @override
  Future<void> cancel() async {
    final StreamController<LlmStreamEvent>? controller = _generation;
    if (controller != null && !controller.isClosed) {
      controller.add(const LlmErrorEvent(AppError.generationCancelled));
      await controller.close();
    }
  }

  @override
  Future<void> dispose() async {}
}

/// 可控的假模型目录：只记录切换请求，不加载任何原生库。
class FakeCatalog implements ModelCatalog {
  FakeCatalog(this._models, {this.currentId});

  final List<ModelInfo> _models;
  String? currentId;
  final List<String> switchRequests = <String>[];
  ModelSwitchState _state = const ModelSwitchState();
  final StreamController<ModelSwitchState> _switchController =
      StreamController<ModelSwitchState>.broadcast();

  @override
  List<ModelInfo> get models => _models;

  @override
  ModelInfo? get current {
    for (final ModelInfo info in _models) {
      if (info.id == currentId) {
        return info;
      }
    }
    return _models.isEmpty ? null : _models.first;
  }

  @override
  ModelSwitchState get switchState => _state;

  @override
  Stream<ModelSwitchState> get switchChanges => _switchController.stream;

  @override
  Stream<List<ModelInfo>> get modelsChanges =>
      const Stream<List<ModelInfo>>.empty();

  @override
  Future<void> initialize() async {}

  @override
  Future<void> refresh({bool verify = false}) async {}

  @override
  Future<ModelInfo> importModel(
    String sourcePath, {
    String? displayName,
    ModelTier tier = ModelTier.standard,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<void> removeModel(String id) async {}

  @override
  Future<bool> switchTo(String id) async {
    switchRequests.add(id);
    currentId = id;
    _state = ModelSwitchState(
      phase: ModelSwitchPhase.ready,
      targetId: id,
      message: '已切换',
    );
    _switchController.add(_state);
    return true;
  }
}

ModelInfo fakeModel(String id, String title) {
  return ModelInfo(
    id: id,
    displayName: title,
    fileName: '$id.gguf',
    sha256: 'x',
    quantization: 'Q4_K_M',
    nCtx: 2048,
    license: 'test',
    tier: ModelTier.light,
    sizeBytes: 1024,
    verified: true,
  );
}

void main() {
  late Directory tempDir;
  late AppConfigStore config;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('chat_test_');
    config = AppConfigStore(File('${tempDir.path}/config.json'));
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      try {
        await tempDir.delete(recursive: true);
      } on FileSystemException {
        // 测试进程仍持有句柄时忽略清理失败，不影响断言结果。
      }
    }
  });

  Future<void> pumpChat(
    WidgetTester tester, {
    LlmService? service,
    ModelCatalog? catalog,
  }) async {
    final ServiceRegistry registry = ServiceRegistry();
    if (service != null) {
      registry.register<LlmService>(service);
    }
    if (catalog != null) {
      registry.register<ModelCatalog>(catalog);
    }
    registry.register<AppConfigStore>(config);
    await tester.pumpWidget(
      AppScope(
        registry: registry,
        child: const MaterialApp(home: Scaffold(body: ChatPage())),
      ),
    );
    // 配置读取是真实文件 I/O，需要 runAsync 让它完成。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('没有推理能力时展示未启用提示', (WidgetTester tester) async {
    await pumpChat(tester);
    expect(find.text('本版本未启用本地模型'), findsOneWidget);
    expect(find.byKey(const Key('chat-input')), findsNothing);
  });

  testWidgets('发送后展示流式文本，可清空', (WidgetTester tester) async {
    final FakeLlmService service = FakeLlmService();
    await pumpChat(tester, service: service);

    await tester.enterText(find.byKey(const Key('chat-input')), '你好');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pumpAndSettle();
    expect(find.text('你'), findsOneWidget);

    // 完成本轮，让指标行出现。
    if (!service._generation!.isClosed) {
      service._generation!.add(const LlmDoneEvent(
        LlmMetrics(firstTokenMs: 10, totalMs: 20, tokenCount: 1),
      ));
      unawaited(service._generation!.close());
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('tok/s'), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat-clear')));
    await tester.pumpAndSettle();
    expect(find.text('你'), findsNothing);
  });

  testWidgets('生成中可停止，状态栏提示已停止', (WidgetTester tester) async {
    final FakeLlmService service = FakeLlmService();
    await pumpChat(tester, service: service);

    await tester.enterText(find.byKey(const Key('chat-input')), '你好');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('chat-stop')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-stop')));
    await tester.pumpAndSettle();
    expect(find.textContaining('已停止生成'), findsOneWidget);
  });

  testWidgets('模型缺失时禁用输入区', (WidgetTester tester) async {
    final FakeLlmService service = FakeLlmService(ready: false);
    await pumpChat(tester, service: service);
    final TextField input =
        tester.widget<TextField>(find.byKey(const Key('chat-input')));
    expect(input.enabled, isFalse);
    expect(find.textContaining('没有模型'), findsOneWidget);
  });

  testWidgets('发送时采用配置里的温度参数', (WidgetTester tester) async {
    // 真实文件 I/O 必须放在 runAsync 里，否则 FakeAsync 下 Future 永不完成。
    await tester.runAsync(
      () => File('${tempDir.path}/config.json').writeAsString(
        '{"llm.parameters":{"temperature":0.3,"nCtx":512}}',
      ),
    );
    // 在真实异步区里预热配置，避免 FakeAsync 下文件读取挂起。
    await tester.runAsync(config.load);
    final FakeLlmService service = FakeLlmService();
    await pumpChat(tester, service: service);
    expect(
      tester.widget<TextField>(find.byKey(const Key('chat-input'))).enabled,
      isTrue,
      reason: '配置读取完成后模型应处于就绪态',
    );
    await tester.enterText(find.byKey(const Key('chat-input')), '你好');
    await tester.pump();
    await tester.tap(find.byKey(const Key('chat-send')));
    // send() 内部会重新读配置，真实 I/O 需要 runAsync 放行。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(service.lastParameters?.temperature, 0.3);
    expect(service.lastParameters?.nCtx, 512);

    if (!service._generation!.isClosed) {
      unawaited(service._generation!.close());
    }
    await tester.pumpAndSettle();
  });

  testWidgets('有模型目录时展示选择器并能切换', (WidgetTester tester) async {
    final FakeCatalog catalog = FakeCatalog(
      <ModelInfo>[
        fakeModel('m-a', '主档模型'),
        fakeModel('m-b', '轻量档模型'),
      ],
      currentId: 'm-a',
    );
    final FakeLlmService service = FakeLlmService();
    await pumpChat(tester, service: service, catalog: catalog);

    expect(find.byKey(const Key('chat-model-select')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-model-select')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('轻量档模型').last);
    await tester.pumpAndSettle();

    expect(catalog.switchRequests, contains('m-b'));
  });

  testWidgets('没有模型目录时隐藏选择器', (WidgetTester tester) async {
    await pumpChat(tester, service: FakeLlmService());
    expect(find.byKey(const Key('chat-model-select')), findsNothing);
    expect(find.byKey(const Key('chat-input')), findsOneWidget);
  });
}
