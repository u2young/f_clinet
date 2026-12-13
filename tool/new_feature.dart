import 'dart:io';

/// 新功能模块脚手架：生成 `packages/feature_<name>` 的可编译骨架。
///
/// 用法：
///   dart run tool/new_feature.dart monitor
///   dart run tool/new_feature.dart monitor --title 监控 --order 30
///
/// 会做的事：
/// 1. 生成 `packages/feature_<name>`（pubspec / 模块 / 页面 / 单测）；
/// 2. 把新包加进根 `pubspec.yaml` 的 workspace 与 `apps/shell/pubspec.yaml`；
/// 3. 打印装配点需要手动补的两行。
///
/// 不做的事：不修改 `composition_root.dart` —— 装配点是全项目唯一手写文件，
/// 自动改写容易产生"脚本猜错位置"的隐性故障，因此只提示、不代劳。
void main(List<String> args) {
  final _Options options = _Options.parse(args);
  final String moduleId = options.name.startsWith('feature_')
      ? options.name.substring('feature_'.length)
      : options.name;
  if (!RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(moduleId)) {
    _fail('模块名必须是 snake_case 英文标识符，例如 monitor / device_info');
  }

  final Directory root = Directory.current;
  if (!File(_join(<String>[root.path, 'pubspec.yaml'])).existsSync()) {
    _fail('请在仓库根目录执行（未找到根 pubspec.yaml）');
  }

  final String packageName = 'feature_$moduleId';
  final Directory packageDir =
      Directory(_join(<String>[root.path, 'packages', packageName]));
  if (packageDir.existsSync()) {
    _fail('目录已存在：packages/$packageName');
  }

  final String className = '${_pascal(moduleId)}Module';
  final String instanceName = '${_camel(moduleId)}Module';
  final String title = options.title ?? moduleId;
  final int order = options.order ?? 100;

  _write(
    _join(<String>[packageDir.path, 'pubspec.yaml']),
    '''name: $packageName
description: 功能模块：$title。
publish_to: none
version: 0.1.0
resolution: workspace

environment:
  sdk: ^3.6.0

dependencies:
  flutter:
    sdk: flutter
  core_contract:
    path: ../core_contract
  core_ui:
    path: ../core_ui

dev_dependencies:
  flutter_test:
    sdk: flutter
''',
  );

  _write(
    _join(<String>[packageDir.path, 'lib', '$packageName.dart']),
    '''/// $title 模块对外入口：只暴露 const 模块实例，内部实现不导出。
library;

export 'src/${moduleId}_module.dart' show $instanceName;
''',
  );

  _write(
    _join(<String>[packageDir.path, 'lib', 'src', '${moduleId}_module.dart']),
    '''import 'package:core_contract/core_contract.dart';
import 'package:flutter/material.dart';

import '${moduleId}_page.dart';

/// $title 模块（由 `tool/new_feature.dart` 生成）。
///
/// 约束：不 import 其他 feature_*，也不 import llm_runtime；
/// 需要别人提供的能力时用 `registry.findOrNull<接口>()`，取不到就降级。
class $className implements AppModule {
  const $className();

  @override
  String get id => '$moduleId';

  @override
  String get title => '$title';

  @override
  IconData get icon => Icons.extension_outlined;

  @override
  int get order => $order;

  @override
  NavPlacement get nav => NavPlacement.rail;

  @override
  List<RouteSpec> get routes => const <RouteSpec>[
        RouteSpec(path: '/$moduleId', builder: _buildPage),
      ];

  @override
  void register(ServiceRegistry registry) {
    // TODO: 注册本模块对外提供的能力；无能力则留空。
  }
}

Widget _buildPage(BuildContext context) => const ${_pascal(moduleId)}Page();

/// 全项目唯一的模块实例，在 `apps/shell/lib/composition_root.dart` 中装配。
const AppModule $instanceName = $className();
''',
  );

  _write(
    _join(<String>[packageDir.path, 'lib', 'src', '${moduleId}_page.dart']),
    '''import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

/// $title 首页（脚手架生成的占位页）。
class ${_pascal(moduleId)}Page extends StatelessWidget {
  const ${_pascal(moduleId)}Page({super.key});

  @override
  Widget build(BuildContext context) {
    return const AppPagePlaceholder(
      title: '$title',
      description: '本页面由 $packageName 模块贡献，等待替换为真实页面。',
      items: <String>[
        'TODO: 列出本模块的后续事项',
      ],
    );
  }
}
''',
  );

  _write(
    _join(<String>[packageDir.path, 'test', '${moduleId}_module_test.dart']),
    '''import 'package:core_contract/core_contract.dart';
import 'package:$packageName/$packageName.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('模块契约自检', () {
    const AppModule module = $instanceName;
    expect(module.id, '$moduleId');
    expect(module.title, isNotEmpty);
    expect(module.routes, isNotEmpty);
    for (final RouteSpec spec in module.routes) {
      expect(
        spec.path == '/$moduleId' || spec.path.startsWith('/$moduleId/'),
        isTrue,
      );
    }

    final ServiceRegistry registry = ServiceRegistry();
    module.register(registry);
    registry.dispose();
  });
}
''',
  );

  _addWorkspaceMember(root, packageName);
  _addShellDependency(root, packageName);

  stdout.writeln('已生成 packages/$packageName（骨架可编译）');
  stdout.writeln('  · 已加入根 pubspec.yaml 的 workspace');
  stdout.writeln('  · 已加入 apps/shell/pubspec.yaml 的 path 依赖');
  stdout.writeln('');
  stdout.writeln('还差一步 —— 去装配点手动加两行：');
  stdout.writeln('  apps/shell/lib/composition_root.dart');
  stdout.writeln("    import 'package:$packageName/$packageName.dart';");
  stdout.writeln('    $instanceName,');
  stdout.writeln('');
  stdout.writeln('然后执行：flutter pub get && flutter analyze');
}

/// 把新包追加到根 pubspec 的 workspace 列表末尾。
void _addWorkspaceMember(Directory root, String packageName) {
  final File file = File(_join(<String>[root.path, 'pubspec.yaml']));
  final List<String> lines = file.readAsLinesSync();
  final RegExp memberPattern = RegExp(r'^\s+- (packages|apps)/');
  int insertAt = -1;
  for (int i = 0; i < lines.length; i++) {
    if (memberPattern.hasMatch(lines[i])) {
      insertAt = i;
    }
  }
  if (insertAt < 0) {
    _fail('根 pubspec.yaml 里找不到 workspace 成员列表');
  }
  lines.insert(insertAt + 1, '  - packages/$packageName');
  file.writeAsStringSync('${lines.join('\n')}\n');
}

/// 把新包作为 path 依赖插入 apps/shell/pubspec.yaml 的 dependencies 末尾。
void _addShellDependency(Directory root, String packageName) {
  final File file = File(_join(<String>[root.path, 'apps', 'shell', 'pubspec.yaml']));
  if (!file.existsSync()) {
    _fail('找不到 apps/shell/pubspec.yaml');
  }
  final List<String> lines = file.readAsLinesSync();
  final int insertAt = lines.indexWhere(
    (String line) => line.trim() == 'dev_dependencies:',
  );
  if (insertAt < 0) {
    _fail('apps/shell/pubspec.yaml 里找不到 dev_dependencies:');
  }
  lines.insertAll(insertAt, <String>[
    '  $packageName:',
    '    path: ../../packages/$packageName',
    '',
  ]);
  file.writeAsStringSync('${lines.join('\n')}\n');
}

void _write(String path, String content) {
  final File file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
}

String _join(List<String> segments) => segments.join(Platform.pathSeparator);

String _pascal(String snake) => snake
    .split('_')
    .where((String part) => part.isNotEmpty)
    .map((String part) => part[0].toUpperCase() + part.substring(1))
    .join();

String _camel(String snake) {
  final String pascal = _pascal(snake);
  return pascal.isEmpty ? pascal : pascal[0].toLowerCase() + pascal.substring(1);
}

Never _fail(String message) {
  stderr.writeln('错误：$message');
  exit(1);
}

class _Options {
  const _Options({required this.name, this.title, this.order});

  final String name;
  final String? title;
  final int? order;

  static _Options parse(List<String> args) {
    final List<String> positional = <String>[];
    String? title;
    int? order;
    for (int i = 0; i < args.length; i++) {
      final String arg = args[i];
      if (arg == '--title' || arg == '--order') {
        if (i + 1 >= args.length) {
          _fail('参数 $arg 缺少值');
        }
        final String value = args[++i];
        if (arg == '--title') {
          title = value;
        } else {
          order = int.tryParse(value);
          if (order == null) {
            _fail('--order 必须是整数');
          }
        }
      } else if (arg.startsWith('--')) {
        _fail('未知参数：$arg');
      } else {
        positional.add(arg);
      }
    }
    if (positional.length != 1) {
      stderr.writeln(
        '用法：dart run tool/new_feature.dart <name> [--title 标题] [--order 100]',
      );
      exit(1);
    }
    return _Options(name: positional.single, title: title, order: order);
  }
}
