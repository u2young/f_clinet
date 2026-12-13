# f_clinet · Flutter 可插拔客户端

单壳（`apps/shell`）+ **唯一手写装配点**（`apps/shell/lib/composition_root.dart`）的
Flutter 多平台客户端骨架。功能以独立 package 形式装配，**裁剪 = 在分支上删代码**，
删除后无残链（做法见 [docs/branch-trim-sop.md](docs/branch-trim-sop.md)）。

方案与排期见 `docs/` 下两份文档：

- [Flutter可插拔客户端与内置小模型-技术方案.md](docs/Flutter可插拔客户端与内置小模型-技术方案.md)
- [开发计划-Flutter可插拔客户端-第一阶段与多平台.md](docs/开发计划-Flutter可插拔客户端-第一阶段与多平台.md)

## 1. 环境准备

### 1.1 Flutter SDK

要求 **Flutter 3.27 及以上**（根 `pubspec.yaml` 使用 pub workspace，需要 Dart 3.6+）。
建议装在用户目录、不要放进仓库：

```powershell
# 国内网络建议先设置镜像（本次安装即用此方式）
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
$env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn'

git clone --depth 1 -b stable https://github.com/flutter/flutter.git C:\Users\<你>\.local\share\flutter
# 或直接下载镜像的 stable zip 解压到同一位置

# 把 flutter\bin 加入 PATH 后确认
flutter --version
flutter doctor
```

`FLUTTER_STORAGE_BASE_URL` / `PUB_HOSTED_URL` 建议写成用户环境变量，避免每次开终端重设。

### 1.2 Windows 桌面构建依赖

`flutter run -d windows` / `flutter build windows` 需要：

1. **Visual Studio 2022**，安装时勾选「使用 C++ 的桌面开发」（含 MSVC v143、Windows 10/11 SDK、CMake）；
2. Windows 设置里开启「开发者模式」（插件依赖符号链接）；
3. 管理员权限安装（约 6 GB 磁盘）。

只做 `flutter analyze` / `dart run tool/check_boundaries.dart` 时不需要 C++ 工具链。

## 2. 目录结构

```
f_clinet/
├─ pubspec.yaml                       # 仓库根：只用于开启 pub workspace
├─ analysis_options.yaml              # 全仓共用 lint 规则
├─ apps/shell/                        # 唯一应用壳（唯一含 windows/ 等平台工程）
│  └─ lib/
│     ├─ main.dart                    # 只做初始化 + runApp
│     ├─ composition_root.dart        # ★ 全项目唯一装配点
│     └─ app_bootstrap.dart           # 聚合路由/导航，渲染骨架
├─ packages/
│  ├─ core_contract/                  # 契约：AppModule / RouteSpec / ServiceRegistry / AppEvent / AppError
│  ├─ core_ui/                        # 主题、间距、AppScaffold、通用占位组件
│  ├─ core_platform/                  # 日志、应用数据路径、配置读写（纯 Dart）
│  ├─ feature_chat/                   # 对话页（P0 占位）
│  └─ feature_settings/               # 设置页（P0 占位）
├─ tool/check_boundaries.dart         # 依赖方向校验
└─ docs/                              # 方案与计划
```

## 3. 依赖规则（由 `tool/check_boundaries.dart` 强制）

| 包 | 允许依赖的内部包 | 禁止 |
|---|---|---|
| `core_contract` | 无 | 任何实现包 |
| `core_ui` | `core_contract` | `core_platform`、任何 feature |
| `core_platform` | `core_contract` | `core_ui`、任何 feature |
| `llm_runtime` | `core_contract` | `core_ui`、任何 feature |
| `feature_*` | `core_contract`、`core_ui`、`core_platform` | 其他 `feature_*`、`llm_runtime` |
| `apps/shell`（包名 `shell`） | 全部 | — |

跨模块能力一律：**接口放 `core_contract`**，调用方 `registry.findOrNull<T>()`，
取不到就降级渲染 —— 这是删除模块后仍能编译、仍能运行的前提。

> UI 依赖说明：本项目以 **Flutter 3.29.x（Dart 3.7.x）** 为基线，UI 统一
> `import 'package:flutter/material.dart';`。Flutter 3.47 起 Material 库会拆成独立的
> `material_ui` 包并废弃 `flutter/material.dart`，**升级到 3.47+ 时需要同步迁移**这两处
> （import 与 pubspec 依赖）。
> `core_contract` 只依赖 `flutter/widgets`，`core_platform` 完全不依赖 Flutter。

## 4. 常用命令

```powershell
flutter pub get                          # 根目录执行，workspace 一次拉齐所有包
flutter analyze                          # 静态检查（要求 0 issue）
dart run tool/check_boundaries.dart      # 依赖边界校验（违规退出码 1）
flutter run -d windows                   # 本地运行（需 1.2 的 C++ 工具链）
flutter test                             # 单测
```

## 5. 新增一个功能模块

1. 在 `packages/` 下新建 `<feature_x>/`（或 P1 起用 `dart run tool/new_feature.dart <name>`）；
2. `pubspec.yaml` 加 `resolution: workspace`，依赖只允许 `core_contract` / `core_ui` / `core_platform`；
3. 实现 `AppModule`，导出 `const` 实例；
4. `apps/shell/pubspec.yaml` 加一行 path 依赖；
5. `apps/shell/lib/composition_root.dart` 加一行 import + 一个列表元素；
6. `flutter analyze && dart run tool/check_boundaries.dart`。

## 6. P0 验收

| 验收项 | 命令 / 方式 |
|---|---|
| ① 静态检查 0 issue | `flutter analyze` |
| ② 依赖校验通过 | `dart run tool/check_boundaries.dart`（退出码 0） |
| ③ 两页面可切换 | `flutter run -d windows`，左侧导航切「对话 / 设置」 |
| ④ 违规能被拦住 | 在任一 `feature_*` 里写 `import 'package:feature_chat/feature_chat.dart';`，脚本退出码应为 1 |

P0 阶段导航用自绘 `AppScaffold` + `Navigation` 下标切换；P1 起改为由 `kModules`
生成 `go_router` 路由表（含深链与 404 页）。
