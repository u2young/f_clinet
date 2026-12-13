import 'package:core_contract/core_contract.dart';
import 'package:flutter_test/flutter_test.dart';

class _SettingsService {
  String theme = 'system';
}

class _AnotherService {
  const _AnotherService();
}

class _DisposableService implements Disposable {
  int disposeCount = 0;

  @override
  void dispose() => disposeCount++;
}

void main() {
  group('ServiceRegistry 注册与取用', () {
    test('注册后可按类型取用', () {
      final ServiceRegistry registry = ServiceRegistry();
      final _SettingsService service = _SettingsService();

      registry.register<_SettingsService>(service);

      expect(registry.contains<_SettingsService>(), isTrue);
      expect(registry.length, 1);
      expect(registry.find<_SettingsService>(), same(service));
    });

    test('重复注册默认报错', () {
      final ServiceRegistry registry = ServiceRegistry();
      registry.register<_SettingsService>(_SettingsService());

      expect(
        () => registry.register<_SettingsService>(_SettingsService()),
        throwsA(isA<StateError>()),
      );
      expect(registry.length, 1);
    });

    test('显式 replace 才允许覆盖', () {
      final ServiceRegistry registry = ServiceRegistry();
      final _SettingsService first = _SettingsService();
      final _SettingsService second = _SettingsService();

      registry.register<_SettingsService>(first);
      registry.register<_SettingsService>(second, replace: true);

      expect(registry.find<_SettingsService>(), same(second));
      expect(registry.length, 1);
    });

    test('未注册时 find 抛错、findOrNull 返回 null', () {
      final ServiceRegistry registry = ServiceRegistry();

      expect(registry.findOrNull<_AnotherService>(), isNull);
      expect(
        () => registry.find<_AnotherService>(),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('ServiceRegistry 作用域释放', () {
    test('unregister 移除单个服务并返回是否命中', () {
      final ServiceRegistry registry = ServiceRegistry();
      registry.register<_AnotherService>(const _AnotherService());

      expect(registry.unregister<_AnotherService>(), isTrue);
      expect(registry.unregister<_AnotherService>(), isFalse);
      expect(registry.findOrNull<_AnotherService>(), isNull);
    });

    test('dispose 后取不到服务，并通知 Disposable 释放', () {
      final ServiceRegistry registry = ServiceRegistry();
      final _DisposableService disposable = _DisposableService();
      registry.register<_SettingsService>(_SettingsService());
      registry.register<_DisposableService>(disposable);

      registry.dispose();

      expect(registry.length, 0);
      expect(registry.contains<_SettingsService>(), isFalse);
      expect(registry.findOrNull<_SettingsService>(), isNull);
      expect(
        () => registry.find<_SettingsService>(),
        throwsA(isA<StateError>()),
      );
      expect(disposable.disposeCount, 1);
    });

    test('重复 dispose 不重复通知', () {
      final ServiceRegistry registry = ServiceRegistry();
      final _DisposableService disposable = _DisposableService();
      registry.register<_DisposableService>(disposable);

      registry.dispose();
      registry.dispose();

      expect(disposable.disposeCount, 1);
      expect(registry.length, 0);
    });
  });
}
