import 'dart:io';

import 'package:path/path.dart' as p;

/// 测试共用：从当前目录向上找仓库根，避免依赖固定的工作目录。
Directory repoRoot() {
  Directory dir = Directory.current.absolute;
  for (int i = 0; i < 8; i++) {
    if (File(p.join(dir.path, 'test_assets', 'tiny.gguf')).existsSync()) {
      return dir;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      break;
    }
    dir = parent;
  }
  throw StateError('找不到仓库根目录（test_assets/tiny.gguf 不存在）');
}

/// toy 模型路径。
String tinyModelPath() => p.join(repoRoot().path, 'test_assets', 'tiny.gguf');

/// 非 Windows 平台跳过原生测试（其他平台在 P8/P9 补）。
String? get skipUnlessWindows => Platform.isWindows ? null : '仅 Windows 运行';
