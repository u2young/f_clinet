import 'dart:async';

import 'package:core_contract/core_contract.dart';
import 'package:core_platform/core_platform.dart';
import 'package:flutter_test/flutter_test.dart';

class _PingEvent extends AppEvent {
  const _PingEvent(this.seq);

  final int seq;

  @override
  String get type => 'ping';
}

class _PongEvent extends AppEvent {
  const _PongEvent();

  @override
  String get type => 'pong';
}

/// 等待广播事件投递完成（broadcast 控制器默认异步派发）。
Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  group('AppEventBus 广播', () {
    test('多个订阅者都能收到同一事件', () async {
      final AppEventBus bus = AppEventBus();
      final List<AppEvent> first = <AppEvent>[];
      final List<AppEvent> second = <AppEvent>[];
      final subscriptions = <StreamSubscription<AppEvent>>[];

      subscriptions.add(bus.on<AppEvent>().listen(first.add));
      subscriptions.add(bus.on<AppEvent>().listen(second.add));

      bus.fire(const _PingEvent(1));
      await _flush();

      expect(first.length, 1);
      expect(second.length, 1);

      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await bus.close();
    });
  });

  group('AppEventBus 类型过滤', () {
    test('只收到订阅的消息类型', () async {
      final AppEventBus bus = AppEventBus();
      final List<_PingEvent> pings = <_PingEvent>[];

      final subscription = bus.on<_PingEvent>().listen(pings.add);
      bus.fire(const _PingEvent(1));
      bus.fire(const _PongEvent());
      bus.fire(const _PingEvent(2));
      await _flush();

      expect(pings.map((_PingEvent event) => event.seq), <int>[1, 2]);

      await subscription.cancel();
      await bus.close();
    });
  });

  group('AppEventBus 订阅生命周期', () {
    test('取消订阅后监听数归零且不再收到事件', () async {
      final AppEventBus bus = AppEventBus();
      final List<AppEvent> received = <AppEvent>[];

      expect(bus.activeListeners, 0);
      final subscription = bus.on<AppEvent>().listen(received.add);
      expect(bus.activeListeners, 1);

      await subscription.cancel();
      expect(bus.activeListeners, 0);

      bus.fire(const _PingEvent(1));
      await _flush();
      expect(received, isEmpty);

      await bus.close();
    });

    test('关闭后 fire 抛 StateError', () async {
      final AppEventBus bus = AppEventBus();
      await bus.close();

      expect(() => bus.fire(const _PingEvent(1)), throwsStateError);
    });
  });
}
