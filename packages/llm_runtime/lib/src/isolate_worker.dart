import 'dart:async';
import 'dart:isolate';

import 'bindings.dart';
import 'engine.dart';

/// 引擎工作 isolate 的句柄。
///
/// 约定：
/// * 模型加载与推理都在 worker isolate 里完成，主 isolate 不被阻塞；
/// * token 通过 [generate] 返回的 `Stream<String>` 回传；
/// * [cancel] 直接调用 native（跨 isolate 只传引擎地址），不经过 worker 的消息队列，
///   因此即使 worker 正卡在推理里也能立即生效。
class LlmWorker {
  LlmWorker._(this._responses) : _native = LlmNative.open();

  final ReceivePort _responses;
  final LlmNative _native;
  final Map<int, StreamController<String>> _pending = <int, StreamController<String>>{};
  final Completer<void> _ready = Completer<void>();
  final Completer<void> _disposed = Completer<void>();

  SendPort? _commands;
  int _engineAddress = 0;
  int _nextId = 0;
  StreamSubscription<dynamic>? _subscription;

  /// 启动 worker 并加载模型；加载失败时抛 [LlmException]。
  static Future<LlmWorker> start({
    required String modelPath,
    LlmParams params = const LlmParams(),
  }) async {
    final ReceivePort responses = ReceivePort();
    final LlmWorker worker = LlmWorker._(responses);
    worker._subscription = responses.listen(worker._onMessage);
    await Isolate.spawn(_workerMain, <Object>[responses.sendPort, modelPath, params]);
    await worker._ready.future;
    return worker;
  }

  /// 当前引擎地址（0 表示尚未就绪）。
  int get engineAddress => _engineAddress;

  /// 发起一次生成；流结束时表示本轮完成。
  ///
  /// 取消请调用 [cancel]：流会正常结束（不抛错），调用方可用 [isCancelled] 判断。
  Stream<String> generate({
    required String prompt,
    String? systemPrompt,
    int maxTokens = 128,
    double temperature = 0.7,
    double topP = 0.95,
    int topK = 40,
    int seed = 42,
  }) {
    final SendPort? commands = _commands;
    if (commands == null) {
      throw StateError('worker 尚未就绪');
    }
    final int id = ++_nextId;
    final StreamController<String> controller = StreamController<String>();
    _pending[id] = controller;
    controller.onCancel = () {
      _pending.remove(id);
    };
    commands.send(_GenerateRequest(
      id: id,
      prompt: prompt,
      systemPrompt: systemPrompt,
      maxTokens: maxTokens,
      temperature: temperature,
      topP: topP,
      topK: topK,
      seed: seed,
    ));
    return controller.stream;
  }

  /// 上一轮是否是"被取消"结束的。
  bool isCancelled(int requestId) => _cancelled.contains(requestId);

  final Set<int> _cancelled = <int>{};

  /// 取消当前生成（可在生成流的任意时刻调用）。
  void cancel() {
    if (_engineAddress != 0) {
      _native.cancelAddress(_engineAddress);
    }
  }

  /// 停止 worker 并释放引擎；重复调用安全。
  Future<void> dispose() async {
    final SendPort? commands = _commands;
    if (commands == null || _disposed.isCompleted) {
      await _subscription?.cancel();
      _subscription = null;
      _responses.close();
      return;
    }
    commands.send(const _DisposeRequest());
    try {
      await _disposed.future.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      // worker 未响应时直接断开，避免泄漏端口。
    }
    await _subscription?.cancel();
    _subscription = null;
    _responses.close();
  }

  void _onMessage(dynamic message) {
    if (message is! List<Object?>) {
      return;
    }
    final String type = message[0]! as String;
    switch (type) {
      case 'ready':
        _engineAddress = message[1]! as int;
        _commands = message[2]! as SendPort;
        if (!_ready.isCompleted) {
          _ready.complete();
        }
        break;
      case 'load_failed':
        if (!_ready.isCompleted) {
          _ready.completeError(
            LlmException(LlmErrorCode.fromCode(message[1]! as int), message[2] as String?),
          );
        }
        break;
      case 'token':
        _pending[message[1]! as int]?.add(message[2]! as String);
        break;
      case 'done':
        _finish(message[1]! as int);
        break;
      case 'cancelled':
        final int id = message[1]! as int;
        _cancelled.add(id);
        _finish(id);
        break;
      case 'failed':
        final int id = message[1]! as int;
        final StreamController<String>? controller = _pending.remove(id);
        controller?.addError(
          LlmException(LlmErrorCode.fromCode(message[2]! as int), message[3] as String?),
        );
        controller?.close();
        break;
      case 'disposed':
        if (!_disposed.isCompleted) {
          _disposed.complete();
        }
        break;
    }
  }

  void _finish(int id) {
    final StreamController<String>? controller = _pending.remove(id);
    controller?.close();
  }
}

/// worker isolate 入口：加载引擎后进入"接收生成请求"的循环。
Future<void> _workerMain(List<Object> args) async {
  final SendPort toMain = args[0] as SendPort;
  final String modelPath = args[1] as String;
  final LlmParams params = args[2] as LlmParams;

  final ReceivePort commands = ReceivePort();
  LlmEngine engine;
  try {
    engine = LlmEngine.load(modelPath, params: params);
  } on LlmException catch (error) {
    toMain.send(<Object>['load_failed', error.code.code, error.detail ?? '']);
    commands.close();
    return;
  }

  toMain.send(<Object>['ready', engine.address, commands.sendPort]);

  commands.listen((dynamic message) {
    if (message is _GenerateRequest) {
      try {
        engine.generate(
          prompt: message.prompt,
          systemPrompt: message.systemPrompt,
          maxTokens: message.maxTokens,
          temperature: message.temperature,
          topP: message.topP,
          topK: message.topK,
          seed: message.seed,
          onToken: (String piece) => toMain.send(<Object>['token', message.id, piece]),
        );
        toMain.send(<Object>['done', message.id]);
      } on LlmException catch (error) {
        if (error.code == LlmErrorCode.cancelled) {
          toMain.send(<Object>['cancelled', message.id]);
        } else {
          toMain.send(<Object>['failed', message.id, error.code.code, error.detail ?? '']);
        }
      }
    } else if (message is _DisposeRequest) {
      engine.dispose();
      toMain.send(<Object>['disposed']);
      commands.close();
      Isolate.exit();
    }
  });
}

class _GenerateRequest {
  const _GenerateRequest({
    required this.id,
    required this.prompt,
    required this.systemPrompt,
    required this.maxTokens,
    required this.temperature,
    required this.topP,
    required this.topK,
    required this.seed,
  });

  final int id;
  final String prompt;
  final String? systemPrompt;
  final int maxTokens;
  final double temperature;
  final double topP;
  final int topK;
  final int seed;
}

class _DisposeRequest {
  const _DisposeRequest();
}
