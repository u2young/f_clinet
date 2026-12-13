import 'dart:io';

import 'package:yaml/yaml.dart';

/// 依赖方向校验：扫描 `packages/*` 与 `apps/*` 的 pubspec 依赖 + lib 内 import。
///
/// 规则（与《开发计划》§1.2 一致）：
/// 1. `core_contract` 不允许依赖任何内部包；
/// 2. `core_ui` 只允许依赖 `core_contract`；`core_platform` 只允许依赖 `core_contract`；
/// 3. `llm_runtime` 只允许依赖 `core_contract`；
/// 4. `feature_*` 只允许依赖 `core_contract` / `core_ui` / `core_platform`，
///    禁止引用其他 `feature_*`，禁止引用 `llm_runtime`；
/// 5. 只有 `apps/shell`（包名 `shell`）可以依赖全部内部包；
/// 6. 未登记的新包默认不允许依赖任何内部包（强制先补策略）。
///
/// 用法：`dart run tool/check_boundaries.dart`，违规时退出码 1。
void main(List<String> args) {
  final Directory root = Directory.current;
  final Map<String, _Package> packages = _discoverPackages(root);
  if (packages.isEmpty) {
    stderr.writeln('未发现任何 package，请在仓库根目录执行。');
    exit(1);
  }
  final Set<String> internalNames = <String>{
    ...packages.keys,
    ..._reservedInternalNames,
  };
  final List<_Violation> violations = <_Violation>[];

  for (final _Package package in packages.values) {
    final Set<String> allowed =
        _allowedDependencies(package.name, internalNames);

    // 1) pubspec 里的内部包依赖
    for (final String dep in package.declaredDependencies) {
      if (!internalNames.contains(dep) || dep == package.name) {
        continue;
      }
      if (!allowed.contains(dep)) {
        violations.add(_Violation(
          location: package.pubspecPath,
          target: dep,
          reason: _reason(package.name, dep),
        ));
      }
    }

    // 2) lib 内的 package: import / export
    for (final File file in package.dartFiles) {
      final List<String> lines = file.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        final String? target = _importedInternalPackage(lines[i], internalNames);
        if (target == null || target == package.name) {
          continue;
        }
        if (!allowed.contains(target)) {
          violations.add(_Violation(
            location: '${_relative(file.path, root)}:${i + 1}',
            target: target,
            reason: _reason(package.name, target),
          ));
        }
      }
    }
  }

  if (violations.isEmpty) {
    stdout.writeln(
      '依赖边界检查通过：${packages.length} 个包，0 处违规'
      '（${packages.keys.join(', ')}）',
    );
    exit(0);
  }

  stderr.writeln('依赖边界检查失败：${violations.length} 处违规\n');
  for (final _Violation violation in violations) {
    stderr.writeln('  [违规] ${violation.location} → ${violation.target}');
    stderr.writeln('         ${violation.reason}');
  }
  stderr.writeln('\n修复方式：跨模块能力请走 core_contract 的接口 + '
      'ServiceRegistry.findOrNull 可选降级，不要在模块之间直接 import。');
  exit(1);
}

/// 允许依赖的内部包集合。
Set<String> _allowedDependencies(String packageName, Set<String> allNames) {
  if (packageName == 'shell') {
    return allNames;
  }
  if (packageName.startsWith('feature_')) {
    return <String>{'core_contract', 'core_ui', 'core_platform'};
  }
  const Map<String, Set<String>> fixed = <String, Set<String>>{
    'core_contract': <String>{},
    'core_ui': <String>{'core_contract'},
    'core_platform': <String>{'core_contract'},
    'llm_runtime': <String>{'core_contract'},
  };
  return fixed[packageName] ?? <String>{};
}

/// 给出人类可读的违规原因。
String _reason(String from, String to) {
  if (from.startsWith('feature_') && to.startsWith('feature_')) {
    return '功能模块之间禁止互相引用（需要共享逻辑请下沉到 core_contract / core_ui）';
  }
  if (from.startsWith('feature_') && to == 'llm_runtime') {
    return '功能模块禁止直接引用 llm_runtime，只能通过 core_contract 的接口取用';
  }
  if (to.startsWith('feature_') && from != 'shell') {
    return '功能模块只能被 apps/shell 引用，否则删除模块会留下残链';
  }
  if (from == 'core_contract') {
    return 'core_contract 是契约层，禁止依赖任何内部实现包';
  }
  if (from == 'core_ui' && to == 'core_platform') {
    return 'core_ui 禁止依赖 core_platform（依赖方向：core_ui → core_contract ← core_platform）';
  }
  if (from == 'core_platform' && to == 'core_ui') {
    return 'core_platform 禁止依赖 core_ui（core_platform 必须与 UI 无关）';
  }
  if (from.startsWith('core_') && to.startsWith('feature_')) {
    return '核心层禁止依赖功能模块（依赖方向必须自下而上）';
  }
  if (!_knownPackages.contains(from)) {
    return '未在 check_boundaries.dart 的依赖策略里登记的包，默认不允许依赖任何内部包；'
        '请先把 $from 的策略补进 _allowedDependencies';
  }
  return '依赖方向违规：$from 不允许依赖 $to';
}

/// 已登记策略的包名（仅用于给出更准确的提示）。
const Set<String> _knownPackages = <String>{
  'core_contract',
  'core_ui',
  'core_platform',
  'llm_runtime',
  'shell',
};

/// 预留的内部包名：目录尚未创建时也按内部包处理，
/// 避免后续阶段（如 P2 的 llm_runtime）先写出违规 import 却没被拦住。
const Set<String> _reservedInternalNames = <String>{'llm_runtime'};

/// 从 `packages/*` 与 `apps/*` 中发现包。
Map<String, _Package> _discoverPackages(Directory root) {
  final Map<String, _Package> result = <String, _Package>{};
  for (final String group in <String>['packages', 'apps']) {
    final Directory groupDir = Directory('${root.path}${Platform.pathSeparator}$group');
    if (!groupDir.existsSync()) {
      continue;
    }
    for (final FileSystemEntity entity in groupDir.listSync()) {
      if (entity is! Directory) {
        continue;
      }
      final File pubspec =
          File('${entity.path}${Platform.pathSeparator}pubspec.yaml');
      if (!pubspec.existsSync()) {
        continue;
      }
      final Object? document = loadYaml(pubspec.readAsStringSync());
      if (document is! YamlMap) {
        stderr.writeln('无法解析 ${pubspec.path}');
        exit(1);
      }
      final Object? name = document['name'];
      if (name is! String) {
        stderr.writeln('${pubspec.path} 缺少 name 字段');
        exit(1);
      }
      result[name] = _Package(
        name: name,
        pubspecPath: _relative(pubspec.path, root),
        declaredDependencies: _internalDependencyNames(document),
        dartFiles: _dartFiles(Directory('${entity.path}${Platform.pathSeparator}lib')),
      );
    }
  }
  return result;
}

/// pubspec 中声明的依赖名字（dependencies + dev_dependencies）。
Set<String> _internalDependencyNames(YamlMap pubspec) {
  final Set<String> names = <String>{};
  for (final String section in <String>['dependencies', 'dev_dependencies']) {
    final Object? deps = pubspec[section];
    if (deps is YamlMap) {
      for (final Object? key in deps.keys) {
        if (key is String) {
          names.add(key);
        }
      }
    }
  }
  return names;
}

/// 递归列出 lib 下的 dart 文件。
List<File> _dartFiles(Directory libDir) {
  if (!libDir.existsSync()) {
    return const <File>[];
  }
  return libDir
      .listSync(recursive: true)
      .whereType<File>()
      .where((File file) => file.path.endsWith('.dart'))
      .toList();
}

final RegExp _importPattern = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]package:([a-zA-Z0-9_]+)/''',
);

/// 若该行引用了内部包，返回包名。
String? _importedInternalPackage(String line, Set<String> internalNames) {
  final RegExpMatch? match = _importPattern.firstMatch(line);
  if (match == null) {
    return null;
  }
  final String name = match.group(1)!;
  return internalNames.contains(name) ? name : null;
}

String _relative(String path, Directory root) {
  final String prefix = '${root.path}${Platform.pathSeparator}';
  return path.startsWith(prefix) ? path.substring(prefix.length) : path;
}

class _Package {
  const _Package({
    required this.name,
    required this.pubspecPath,
    required this.declaredDependencies,
    required this.dartFiles,
  });

  final String name;
  final String pubspecPath;
  final Set<String> declaredDependencies;
  final List<File> dartFiles;
}

class _Violation {
  const _Violation({
    required this.location,
    required this.target,
    required this.reason,
  });

  final String location;
  final String target;
  final String reason;
}
