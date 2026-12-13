import 'dart:async';

import 'package:core_contract/core_contract.dart';

/// 应用内事件总线：广播语义 + 按类型过滤 + 活跃订阅计数。
///
/// 事件只用于"不关心提供方是谁"的异步通知；跨模块通信优先走
/// [ServiceRegistry] 的接口，只有在"一对多通知"时才用总线。
///
/// 订阅请优先用 [on]，它会计入 [activeListeners]；[events] 是未计数的原始流。
class AppEventBus {
  final StreamController<AppEvent> _controller =
      StreamController<AppEvent>.broadcast();

  /// 经过 [on] 建立且尚未取消的订阅。
  final Set<StreamSubscription<dynamic>> _active =
      <StreamSubscription<dynamic>>{};

  /// 活跃订阅数；单测用它断言"取消订阅后归零"。
  int get activeListeners => _active.length;

  /// 所有事件的原始广播流（不计数，一般只在调试或日志中使用）。
  Stream<AppEvent> get events => _controller.stream;

  /// 只订阅 [T] 类型（含子类）的事件。
  Stream<T> on<T extends AppEvent>() {
    final Stream<T> source = _controller.stream
        .where((AppEvent event) => event is T)
        .cast<T>();
    late final StreamController<T> controller;
    StreamSubscription<T>? subscription;
    controller = StreamController<T>(
      onListen: () {
        final StreamSubscription<T> sub = source.listen(
          controller.add,
          onError: controller.addError,
        );
        subscription = sub;
        _active.add(sub);
      },
      onCancel: () {
        final StreamSubscription<T>? sub = subscription;
        subscription = null;
        if (sub == null) {
          return null;
        }
        _active.remove(sub);
        return sub.cancel();
      },
    );
    return controller.stream;
  }

  /// 广播一个事件。
  ///
  /// 总线已关闭时抛 [StateError]：宁可启动期暴露装配错误，也不要静默丢事件。
  void fire(AppEvent event) {
    if (_controller.isClosed) {
      throw StateError('事件总线已关闭，不能再 fire');
    }
    _controller.add(event);
  }

  /// 关闭总线并清空订阅计数。
  Future<void> close() async {
    _active.clear();
    await _controller.close();
  }
}
