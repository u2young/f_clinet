# Flutter 可插拔客户端 + 内置离线小模型 —— 完整开发计划

- 版本：v0.1（待评审，可直接照此执行）
- 日期：2026-12-13
- 配套文档：[Flutter可插拔客户端与内置小模型-技术方案.md](./Flutter可插拔客户端与内置小模型-技术方案.md)
- 关系说明：选型理由、平台限制、体积构成的论证在方案文档中，本文件只写"怎么做、做多久、怎么验收"，不重复论证。

---

## 0. 已锁定前提（不再讨论）

| # | 前提 | 本计划的落地方式 |
|---|---|---|
| 1 | 平台顺序：Windows 10 本地开发优先，之后 macOS / iOS / Android | P0–P7 在 Windows 完成；P8–P10 靠 CI |
| 2 | 模块代码独立、互不 import；**不做编译开关、不做注册表机制**；靠多分支删代码裁剪功能 | 装配点集中为**唯一一个手写文件**；每个模块可"整包删除"，删除后编译不残链（§1.4） |
| 3 | 推理引擎 llama.cpp + GGUF，自建薄 FFI 插件 | `packages/llm_runtime` + `native/llama` 两层分离（§1.1） |
| 4 | 原生引擎在 CI 单独预编译为 DLL/静态库，Flutter 侧只链接产物 | 两条独立 workflow，通过 Release 产物交接（§4.1） |
| 5 | 第一阶段 = 内置小模型离线调用示例；本地只有 Win10，其他平台靠 GitHub Actions 验证 | P6 结束时交付可安装、可断网对话的 Windows 程序 |

**由此产生的一条设计后果**（只需记住，不必论证）：既然没有编译开关，产物里一定会包含所有已装配模块的代码。因此"裁剪"= 在分支上删代码。为让删除不产生残链，**全项目只允许一个装配点**，且**跨模块依赖一律走 `core_contract` 里的接口 + 可选降级**（§1.5）。

**工作量口径**：1 人日 = 1 名熟悉 Dart/Flutter 的开发 1 天（含自测，不含会议、评审、等待 CI）。所有估算均为"净工"，汇总时统一加 20% 缓冲。

---

## 1. 仓库与目录结构

### 1.1 目录树与落位规则

```
f_clinet/
├─ pubspec.yaml                     # pub workspace 根（Dart 3.6+ 自带，不引 melos）
├─ .github/workflows/
│  ├─ ci.yml                        # 静态检查 + 单测（ubuntu，最便宜）
│  ├─ engine-windows.yml            # 原生引擎预编译（windows）→ Release 资产
│  ├─ app-windows.yml               # Flutter 应用构建 + 安装包（windows）
│  ├─ app-android.yml               # P8 起启用
│  └─ app-apple.yml                 # P9/P10 起启用
├─ apps/
│  └─ shell/                        # 唯一应用壳（flutter create --platforms=windows）
│     ├─ lib/main.dart              # 只做 bootstrap
│     ├─ lib/composition_root.dart  # ★ 唯一装配点（手写，全项目只此一处 import 各模块）
│     └─ windows/ …
├─ packages/
│  ├─ core_contract/                # 契约：接口、DTO、事件、错误码、路由规格
│  ├─ core_ui/                      # 主题、布局骨架、原子组件
│  ├─ core_platform/                # 日志、配置、路径、文件、进程
│  ├─ feature_chat/                 # 功能模块：对话页
│  ├─ feature_settings/             # 功能模块：设置页
│  ├─ feature_monitor/              # 监控模块：采集 + 面板 + 导出（可整包删除）
│  └─ llm_runtime/                  # 能力模块：Dart FFI API + 各平台原生工程
│     ├─ lib/                       # 对外 API（仅此入口可被 shell 引用）
│     ├─ src/llm_shim.c             # C ABI 垫片
│     ├─ windows/CMakeLists.txt     # 只链接预编译产物，不拉源码
│     └─ third_party/llm_engine/    # ★ 预编译产物落位（gitignore）
├─ native/
│  └─ llama/                        # 引擎构建工程（CI 专用，本地可选）
│     ├─ CMakeLists.txt             # FetchContent + 固定 tag
│     └─ build.ps1
├─ tool/
│  ├─ check_boundaries.dart         # 依赖方向/跨模块 import 校验
│  └─ new_feature.dart              # 新模块脚手架
├─ scripts/
│  ├─ fetch_engine.ps1              # 从 Release 拉预编译引擎
│  ├─ fetch_model.ps1               # 下载模型 + sha256 校验
│  └─ package.ps1                   # 打安装包 + 体积统计
├─ models/                          # ★ 模型落位（gitignore，不提交）
│  └─ manifest.json
├─ build/                           # 构建产物（gitignore）
├─ artifacts/                       # 安装包输出（gitignore）
└─ docs/
```

**关键落位规则**

| 内容 | 放哪 | 是否入库 | 说明 |
|---|---|---|---|
| 应用壳 | `apps/shell` | ✅ | 唯一含平台工程目录（windows/android/ios/macos）的地方 |
| 业务代码 | `packages/feature_*` | ✅ | 单元格 = 一个模块 = 一个 package = 一条删除边界 |
| 契约 | `packages/core_contract` | ✅ | 只放抽象，不放实现与第三方 SDK |
| 原生引擎源码构建工程 | `native/llama` | ✅（不 vendor llama.cpp 源码） | FetchContent + 固定 tag，只有 CMakeLists 与脚本 |
| 预编译引擎产物 | `packages/llm_runtime/third_party/llm_engine/<platform>/` | ❌ gitignore | CI 产出 → Release → `fetch_engine.ps1` 拉取 |
| 模型文件（350–500 MB） | `models/` | ❌ gitignore | 不入 git、不入 artifact；见 §4.4 |
| 安装包（≈450 MB） | `artifacts/` 本地 / Release 资产 | ❌ | **不上 artifact**（Free 计划仅 500 MB） |
| 玩具测试模型（10–30 MB） | `test_assets/tiny.gguf` | ✅ | CI 引擎测试用，唯一允许入库的模型 |

### 1.2 依赖方向（硬约束）

```
                 ┌────────────────┐
      ┌─────────►│  core_contract │◄─────────┐
      │          └────────────────┘          │
      │                   ▲                  │
┌─────┴──────┐      ┌─────┴──────┐     ┌─────┴──────┐
│ core_ui    │      │ feature_*  │     │llm_runtime │
└─────┬──────┘      └─────┬──────┘     └─────┬──────┘
      │                   │                  │
      └───────────► core_platform ◄──────────┘
                          ▲
                    apps/shell（唯一可 import 所有层）
```

| 包 | 允许依赖 | 禁止依赖 |
|---|---|---|
| `core_contract` | 仅 `meta`/`collection` 等纯 Dart 工具库 | 任何 UI、任何第三方 SDK、任何 feature |
| `core_ui` | `core_contract`、Flutter | `core_platform`、任何 feature、任何原生库 |
| `core_platform` | `core_contract` | `core_ui`、任何 feature |
| `feature_*` | `core_contract`（必需）、`core_ui`/`core_platform`（可选） | **其他 `feature_*`**、`llm_runtime`（只能依赖其接口） |
| `feature_monitor` | `core_contract`、`core_platform`、`fl_chart`（纯 Dart） | 其他 `feature_*`、`llm_runtime`（推理指标只消费 `LlmService` 事件） |
| `llm_runtime` | `core_contract`、`ffi`、`path` | `core_ui`、任何 feature |
| `apps/shell` | 全部 | — |

**允许共享的内容**（只有这三类，其余一律下沉或复制）

1. 接口与数据契约：`LlmService`、`AppEvent`、错误码、`RouteSpec`、分页/结果类型。
2. 视觉与交互规范：主题、间距、按钮/空态/加载态组件。
3. 平台无关基础设施：日志、配置读写、路径解析。

**禁止共享**：可变单例、业务状态、页面实现、第三方 SDK 实例。若两个模块都需要同一段业务逻辑，**下沉到 `core_contract`/`core_ui` 作为一个新 API**，而不是让 A import B。

### 1.3 装配点：唯一允许"知道所有模块"的文件

```dart
// apps/shell/lib/composition_root.dart —— 全项目唯一装配点
import 'package:core_contract/core_contract.dart';
import 'package:feature_chat/feature_chat.dart';
import 'package:feature_settings/feature_settings.dart';
import 'package:llm_runtime/llm_runtime.dart';

/// 新增模块：加两行（import + 列表元素）
/// 删除模块：删两行 + 删 pubspec 一行（见 §1.4）
const List<AppModule> kModules = <AppModule>[
  chatModule,
  settingsModule,
  llmRuntimeModule,
];
```

`main.dart` 只做：`runApp(AppBootstrap(modules: kModules))`。壳内部用 `kModules` 聚合路由、导航项、服务注册，**不含任何 `if (moduleId == ...)` 判断**。

### 1.4 删除一个模块的 6 步（必须零残链）

以删除 `feature_chat` 为例：

| 步骤 | 操作 | 验证方式 |
|---|---|---|
| 1 | 删除 `packages/feature_chat/` 整个目录 | 目录不存在 |
| 2 | 删除 `apps/shell/pubspec.yaml` 中对应一行 path 依赖 | `flutter pub get` 成功 |
| 3 | 删除 `composition_root.dart` 中该模块的 import 与列表元素 | 文件内 grep 不到 `feature_chat` |
| 4 | 删除该模块的测试/golden 文件（如独立目录） | `flutter test` 无缺失引用 |
| 5 | `dart run tool/check_boundaries.dart && flutter analyze` | 退出码 0，0 violation |
| 6 | `flutter build windows --release` | 构建成功，无 "undefined" / "not found" 报错 |

**能这样做的前提**：模块之间不互相 import，且跨模块能力通过接口 + 可选降级获取（§1.5）。这两条由 `check_boundaries.dart` 在 CI 强制。

### 1.5 可选能力降级（保证删除不留残链的核心手法）

`feature_chat` 需要模型能力，但**不允许 import `llm_runtime`**。做法：

```dart
// core_contract：只定义接口
abstract interface class LlmService {
  Stream<String> generate({required String prompt, int maxTokens});
  Future<void> cancel();
}

// feature_chat：取不到就降级，不报错、不编译失败
final llm = registry.findOrNull<LlmService>();
if (llm == null) return const LlmUnavailableView(); // 「本版本未启用本地模型」
```

- 删除 `llm_runtime` 后，`feature_chat` 编译通过、运行显示提示页 → 零残链。
- `settings` 同理：所有"依赖别人提供的东西"都用 `findOrNull`，而不是构造注入的必填参数。

### 1.6 分支策略（配合"多分支删代码"）

| 分支 | 内容 | 用途 |
|---|---|---|
| `main` | 全模块（chat + settings + llm） | 主开发线，CI 全绿 |
| `sku/lite` | 从 main 起，按 §1.4 删除模块 | 轻量发行版；**只做减法，不回合并到 main** |
| `sku/<行业>` | 同上 | 定制版 |
| `release/*` | tag 前冻结 | 出包 |

规则：**只允许 main → sku 的单向派生**；sku 分支的修复若需回流，请在 main 上改后重新派生（避免双向合并把删掉的代码带回来）。

---

## 2. 阶段总览

| 阶段 | 目标 | 净人日 | 依赖 | 环境 |
|---|---|---|---|---|
| P0 | 仓库骨架 + 模块契约 + 两个空页面跑起来 | 4.5 | — | 本地 Windows |
| P1 | 装配闭环 + 删除演练 + 边界校验脚本 | 3 | P0 | 本地 Windows |
| P2 | 原生推理层（Windows DLL + FFI + 流式 + 取消 + 多模型目录/切换） | 11.5 | P0 | 本地 Windows + CI |
| P3 | 对话功能接入 + 模型选择器 + 会话存档（SQLite） | 10 | P1、P2 | 本地 Windows |
| P3.5 | 模型对比模块（同一 prompt 串行跑 A/B，并排与指标留存） | 3.5 | P2、P3 | 本地 Windows |
| P4 | 安装包 + 体积门禁 + 干净机验收 | 3.5 | P3.5 | 本地 Windows |
| P5 | CI 双流水线（引擎 / 应用）+ 缓存 + 产物发布 | 6 | P0、P2 | CI |
| P6 | 第一阶段收口（指标回填、发布说明、演示） | 2 | P4、P5 | 本地 + CI |
| **第一阶段合计** | | **44** | | |
| P7 | 监控与可观测性（采集 + 面板 + 开销预算 + 导出） | 10 | P6 | 本地 Windows（其他端随后续阶段补） |
| P8 | Android 铺开（含 Android 采集器） | 10 | P7 | CI + 安卓真机 |
| P9 | macOS 铺开（含 macOS 采集器） | 8 | P7 | CI + macOS 设备 |
| P10 | iOS 铺开（含 iOS 采集器） | 12 | P9 | CI + iPhone |
| P11 | 治理与发布节奏 | 5 | P8–P10 | 本地 + CI |
| **交付合计** | | **89** | | |

> 加 20% 缓冲后：第一阶段约 **53 人日**、监控约 **12 人日**、多平台约 **42 人日**，**合计约 107 人日**。工期换算见 §6。
>
> 新增需求（模型切换 / 模型对比 / 会话存档）使第一阶段净人日从 32 增至 44（+12），
> 其中模型目录与切换计入 P2（+3.5）、模型选择器与会话存档计入 P3（+5）、对比模块单列 P3.5（+3.5）。

---

## 3. 各阶段任务清单

> 环境标注：**本地** = 可在 Windows 10 本机完成；**CI** = 必须靠 GitHub Actions 验证；**mac** = 必须 macOS 设备/环境。

### P0 · 仓库骨架与模块契约（4.5 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P0-T1 | 初始化仓库：`.gitignore`（排除 `build/`、`models/`、`third_party/llm_engine/`、`artifacts/`）、根 `pubspec.yaml` 开 pub workspace、`docs/` 归档两份文档 | 0.5 | 本地 | `flutter pub get` 在根目录成功 |
| P0-T2 | 创建 `apps/shell`（`flutter create --platforms=windows --org com.xxx`），删除示例计数器代码，留空壳 | 0.5 | 本地 | `flutter run -d windows` 出空白窗口 |
| P0-T3 | `core_contract`：`AppModule`、`RouteSpec`、`ServiceRegistry`、`AppEvent` 基类、`AppError` 枚举 | 0.5 | 本地 | 包可被 shell 引用，`flutter analyze` 0 issue |
| P0-T4 | `core_ui`：主题（配色/字号/间距）、`AppScaffold`（左导航 + 内容区） | 0.5 | 本地 | 壳显示左侧导航栏骨架 |
| P0-T5 | `core_platform`：日志（分级 + 文件落盘）、应用数据路径、配置读写 | 0.5 | 本地 | 启动日志写入 `%LOCALAPPDATA%\<app>\logs\` |
| P0-T6 | `feature_chat`、`feature_settings` 骨架（各一个页面 + `const` 模块实例） | 0.5 | 本地 | 两页面可被导航切换 |
| P0-T7 | `composition_root.dart` + `AppBootstrap`：聚合路由与导航 | 0.5 | 本地 | 新增/删除列表元素，导航立即增减 |
| P0-T8 | `tool/check_boundaries.dart`：扫描 `packages/*/lib` 的 import，禁止 feature 互引、禁止 feature 引 `llm_runtime`、禁止非 shell 引 feature | 0.5 | 本地 | 故意写一行违规 import → 脚本非 0 退出 |
| P0-T9 | README（环境准备）+ `docs/branch-trim-sop.md`（§1.4 的 6 步 + 分支策略） | 0.5 | 本地 | 新人照文档能跑起来 |
| **P0 验收** | ① `flutter analyze` 0 issue；② `dart run tool/check_boundaries.dart` 退出码 0；③ `flutter run -d windows` 能看到两个页面并切换；④ 违反依赖规则时脚本能拦住 | | | |

### P1 · 装配闭环与删除演练（3 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P1-T1 | 路由聚合：由 `kModules` 生成 `go_router` 路由表；404 页；路由 path 冲突在启动时断言 | 0.5 | 本地 | 两个模块各注册 2 条子路由，全部可达 |
| P1-T2 | `ServiceRegistry` 完整实现（`register`/`find`/`findOrNull`/作用域释放）+ 单测 | 0.5 | 本地 | 单测覆盖注册、重复注册报错、释放后不可取 |
| P1-T3 | `AppEventBus`（广播 Stream + 类型过滤）+ 单测 | 0.25 | 本地 | 订阅/取消订阅无泄漏（单测断言监听数归零） |
| P1-T4 | `tool/new_feature.dart`：生成模块目录骨架（pubspec、lib、page、module、测试、文档段） | 0.5 | 本地 | 一条命令生成可编译的新模块，并自动提示"去 composition_root 加两行" |
| P1-T5 | **删除演练**：在临时分支按 §1.4 删掉 `feature_settings`，跑完整验证链 | 0.5 | 本地 | analyze/test/build 全绿；全仓 grep `feature_settings` 为 0 命中 |
| P1-T6 | 模块契约单测：每个模块 `id` 唯一、路由 path 唯一、`nav` 合法 | 0.5 | 本地 | 违反时测试失败 |
| P1-T7 | 把 P0-T8 的校验接入 CI `check` job 草案（先只跑 ubuntu 的 analyze/test） | 0.25 | CI | PR 上出现绿色 check |
| **P1 验收** | ① 删除演练通过且零残链；② `new_feature` 生成的新模块 30 分钟内能跑起来；③ 契约单测覆盖全部模块 | | | |

### P2 · 原生推理层（Windows）（11.5 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P2-T1 | `native/llama/CMakeLists.txt`：FetchContent 拉 llama.cpp（固定 tag + commit hash），只编译库，关 examples/tests/curl | 1 | 本地 | 本地产出 `llama.lib` + 头文件；重复构建命中缓存 |
| P2-T2 | `src/llm_shim.c`：C ABI 垫片（load / chat 流式回调 / cancel / free / 错误串），封装 chat template | 1.5 | 本地 | 用最小 C 控制台程序直接加载 toy 模型并打印 token |
| P2-T3 | `packages/llm_runtime/lib/src/bindings.dart`：FFI 声明 + 平台库名解析 | 1 | 本地 | 单测能 `DynamicLibrary.open` 成功 |
| P2-T4 | `engine.dart`：生命周期（load 幂等、dispose、错误码映射）、参数结构体 | 1 | 本地 | 连续 load/dispose 20 次 RSS 不增长（±10%） |
| P2-T5 | `isolate_worker.dart`：推理在独立 isolate，`Stream<String>` 回传，`cancel()` 生效 | 1.5 | 本地 | 生成中取消，500 ms 内停止；UI isolate 无阻塞 |
| P2-T6 | `packages/llm_runtime/windows/CMakeLists.txt`：**只链接 `third_party/llm_engine/windows/x64` 的预编译产物**，不参与 llama.cpp 源码编译 | 0.75 | 本地 | 清空 `native/` 后仍能构建成功（证明解耦） |
| P2-T7 | toy 模型端到端测试（`test_assets/tiny.gguf`）：加载 → 生成 → 断言非空 → 取消 | 0.75 | 本地 + CI | `dart test` 在 windows runner 通过 |
| P2-T8 | 压力测试：重复加载/释放、超长 prompt 截断、模型文件缺失/损坏的错误路径 | 0.5 | 本地 | 每种异常返回明确错误码，不崩溃 |
| P2-T9 | `core_contract` 新增 `ModelCatalog` / `ModelInfo` / `ModelSwitchState`；manifest 扩字段（`displayName`/`tier`/`parametersB`/`sizeBytes`/`source`/`family`/`addedAt`/`verifiedAt`），旧字段保持兼容 | 0.5 | 本地 | 旧 manifest 不改也能加载；新增字段缺省不报错 |
| P2-T10 | 模型目录实现：扫描 GGUF + 合并 manifest、导入（复制→sha256/大小校验→原子改名）、卸载（禁止删当前模型）、未登记文件标记 `unverified` | 1 | 本地 | 导入 ≥100 MB GGUF 成功且重启仍在；校验失败不改动任何文件 |
| P2-T11 | 模型切换：串行化切换、释放旧 worker → 加载新 worker、失败回滚旧模型并广播错误码；切换状态广播 | 1 | 本地 | 切换期间重复请求被拒绝；sha256 改错时自动回滚且对话可继续 |
| P2-T12 | 切换/导入压测与错误路径：连续切换 20 次、磁盘不足、文件被占用、manifest 损坏 | 1 | 本地 | 20 次切换后 RSS 回到基线 ±10%；四类异常均有明确错误码且不崩溃 |
| **P2 验收** | ① 不依赖 `native/` 源码即可构建插件（解耦成立）；② 流式输出可取消且 <500 ms 生效；③ 20 次加载/释放内存稳定；④ 异常路径全部有明确错误码；⑤ 两个模型可切换，失败自动回滚 | | | |

### P3 · 对话功能接入（10 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P3-T1 | `core_contract` 增加 `LlmService` 接口与流事件类型（`TokenEvent`/`DoneEvent`/`ErrorEvent`） | 0.25 | 本地 | 接口无任何实现细节泄漏（无 GGUF/llama 字样） |
| P3-T2 | `llm_runtime` 导出 `llmRuntimeModule`：向 `ServiceRegistry` 注册 `LlmService` 实现；`feature_chat` 用 `findOrNull` 获取 | 0.5 | 本地 | 移除 `llmRuntimeModule` 后 chat 显示"未启用"而非报错 |
| P3-T3 | 对话页 UI：消息列表、输入框、发送、停止、清空、自动滚动、错误提示 | 1.5 | 本地 | 生成中可输入、可滚动、可停止 |
| P3-T4 | 参数面板：temperature / n_ctx / n_threads / 最大 token（放在 settings 模块，写入 `core_platform` 配置） | 0.75 | 本地 | 改参数后下一次生成生效，重启保持 |
| P3-T5 | 指标展示：首 token 延迟、tok/s、已生成 token 数；日志落盘 | 0.5 | 本地 | 每轮对话指标正确显示 |
| P3-T6 | 模型管理：`models/manifest.json`（id/文件名/sha256/量化/n_ctx/许可）+ 启动校验 + 缺失降级 | 0.75 | 本地 | 改一位 sha256 → 提示校验失败并禁用对话 |
| P3-T7 | 20 条中文 prompt 评测：逐条记录输出、人工判定"可读/不跑题" | 0.75 | 本地 | 通过 ≥16/20，记录归档到 `docs/eval-p1.md` |
| P3-T8 | 对话页模型选择器：读 `ModelCatalog`（`findOrNull` 降级隐藏）、切换进度与禁用、当前模型标识随消息落库 | 0.75 | 本地 | 切换后下一轮推理记录 `model_id` 变化；模块缺失时选择器消失且对话可用 |
| P3-T9 | 会话存档基础：`chat.sqlite`（drift + sqlite3_flutter_libs）、WAL、`sessions`/`messages` 表、发送后 1 s 内落库、流式结束回填指标 | 1.5 | 本地 | 强杀进程重启，会话/消息/参数/指标完整 |
| P3-T10 | 会话侧栏：按更新时间排序、新建、重命名、删除（二次确认 + 级联删消息） | 1.25 | 本地 | 重命名即时生效；删除后消息不残留 |
| P3-T11 | 检索与导出：按标题/内容搜索（≥3 字符）、单会话导出 Markdown/JSON、"清空全部会话" | 0.75 | 本地 | 搜索命中正确；导出文件可正常打开；清空后 DB <100 KB |
| P3-T12 | 存档质量门：迁移测试、异常退出恢复、DB 体积上限、与诊断日志互不影响 | 0.75 | 本地 | v1→v2 迁移不丢数据；删 `diagnostics/` 不影响会话；诊断包不含会话 |
| **P3 验收** | ① 方案文档 §4.5 的 8 条指标逐条打勾（首 token ≤3 s、≥10 tok/s、≥55 fps、20 轮不崩、RSS 达标、体积达标、16/20 可读、CI 可复现）；② §4.6.5「会话存档」5 条全过；③ §4.6.5「模型切换」中与 UI 相关的第 1、2 条通过 | | | |

### P3.5 · 模型对比（3.5 人日）

> 新增独立模块 `feature_compare`，可整包删除；不 import `llm_runtime` / `feature_chat`，只认 `core_contract` 的 `ModelCatalog` 与 `LlmService`。

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P3.5-T1 | 模块骨架：`feature_compare`（pubspec、`/compare` 路由、`nav: rail`、`const` 模块实例）、接入 `composition_root`、`check_boundaries` 通过 | 0.5 | 本地 | 删除模块后 analyze/test/build 全绿，导航少一项 |
| P3.5-T2 | 串行对比执行器：`切换 A → 生成 → 采集 → 释放 → 切换 B → 生成 → 恢复原模型`；参数快照；可用内存守卫（<2.5 GB 或模型 >1.5 GB 拒绝） | 1.25 | 本地 | 对比全程仅 1 个 worker；守卫触发时给出可读提示，不半途失败 |
| P3.5-T3 | 并排 UI：双列流式输出、两侧指标行（首 token / tok/s / 总耗时 / loadMs / 峰值 RSS / token 数）、取消与重跑 | 1 | 本地 | 两侧均产出文本与指标；取消后 <500 ms 停止且状态可恢复 |
| P3.5-T4 | 结果留存：`compare.sqlite`（`compare_runs` 表）、历史列表、导出 Markdown | 0.75 | 本地 | 重启后记录仍在；导出可正常打开且无乱码 |
| **P3.5 验收** | ① §4.6.5「模型对比」5 条全过；② 删除 `feature_compare` 后其余功能不受影响；③ 对比期间峰值 RSS <1.5 GB（0.5B Q4 + n_ctx 2048） | | | |

### P4 · 安装包与本地质量门（3.5 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P4-T1 | Inno Setup 脚本：安装到 `Program Files`、模型复制到 `安装目录\models\`、桌面/开始菜单快捷方式、卸载 | 1 | 本地 | 安装 → 启动 → 卸载 全流程无报错 |
| P4-T2 | 首次启动校验：模型存在 + sha256 匹配 + 版本匹配，不匹配则引导到提示页 | 0.5 | 本地 | 手工删掉模型 → 启动给出明确提示，不白屏 |
| P4-T3 | `scripts/package.ps1`：构建 → 拷贝模型 → 打安装包 → 输出体积报告（分项：exe/dll/模型/资源） | 0.5 | 本地 | 一行命令产出 `artifacts/xxx-setup.exe` + 体积报告 |
| P4-T4 | 干净机验收：Hyper-V/VMware 装一个纯净 Win10（无 VS、无 Flutter），装包 → **断网** → 对话 | 0.5 | 本地 | 断网对话成功，全程无外网请求（用防火墙/抓包确认） |
| P4-T5 | 卸载残留检查：注册表、`%LOCALAPPDATA%` 配置、日志是否按预期保留/清理 | 0.5 | 本地 | 卸载后仅保留用户配置（或全清，按定义二选一并写文档） |
| P4-T6 | 冒烟清单 + 已知问题（无签名 SmartScreen 提示的说明） | 0.5 | 本地 | 清单可被非开发人员照做 |
| **P4 验收** | ① 纯净 Win10 断网可对话；② 体积 ≤ 预算（建议 600 MB）；③ 卸载后无残留进程/句柄；④ 冒烟清单 15 分钟内可跑完 | | | |

### P5 · CI 双流水线（6 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P5-T1 | `ci.yml`：ubuntu 上 `pub get` + `check_boundaries` + `analyze` + `test`（含 engine 的 toy 模型测试用 Linux 版库，或降级为 skip 标注） | 0.5 | CI | PR 触发，1 个 job 全绿 |
| P5-T2 | `engine-windows.yml`：windows runner 构建 llama.cpp + shim → 打 zip（dll/lib/头文件/sha256）→ 发 Release 预发布 | 1.5 | CI | 手动触发产出 `llm-engine-win-x64-<ver>.zip`（≤20 MB） |
| P5-T3 | `scripts/fetch_engine.ps1` + `app-windows.yml`：应用流水线先拉引擎产物再 `flutter build windows` | 1 | CI | 应用流水线日志里能看到"downloaded engine from release" |
| P5-T4 | 缓存策略：Flutter SDK、pub cache、llama 构建目录、模型（sha256 为 key） | 1 | CI | 二次运行命中缓存（日志显示 cache hit） |
| P5-T5 | 产物发布：安装包上传 Release（**不走 artifact**）+ 体积门禁（超预算失败） | 0.75 | CI | tag 推送后 Release 出现安装包；超预算时 job 失败 |
| P5-T6 | 触发策略：PR 只跑 check；手动/tag 跑完整构建；失败通知；缓存损坏兜底（`restore-keys` + 重试） | 0.75 | CI | 三种触发方式行为符合预期 |
| P5-T7 | 从零验证：新建分支、清空缓存、跑一遍完整流水线 | 0.5 | CI | 冷启动一次成功（记录耗时基线） |
| **P5 验收** | ① 引擎与应用两条流水线独立可重跑；② 清空缓存后仍成功；③ Release 上的产物可直接下载安装；④ artifact 存储占用 <100 MB | | | |

### P6 · 第一阶段收口（2 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P6-T1 | 用实测值回填方案文档 §4.5 的 8 条指标（含目标机型型号） | 0.5 | 本地 | 文档中不再有"待实测"字样 |
| P6-T2 | 发布说明模板 + 回滚步骤（回退到上一 tag、模型版本回退） | 0.5 | 本地 | 回滚可在 10 分钟内完成并验证 |
| P6-T3 | 10 分钟演示脚本（安装 → 断网 → 对话 → 停止 → 指标） | 0.5 | 本地 | 非开发人员照脚本可演示 |
| P6-T4 | 阶段复盘：确认 §7 的决策项、记录偏差 | 0.5 | 本地 | 复盘纪要归档 |
| **P6 验收** | **第一阶段最小闭环达成**：干净 Win10 装上、断网、对话、指标达标、CI 可复现 | | | |

### P7 · 监控与可观测性（10 人日）

**目标**：在无服务端（完全离线）的前提下，记录"各端用起来多快、多占资源、错在哪"，并在应用内可视化。监控自身的开销必须可量化、可降级，且整个模块可被整包删除。

**平台范围**：本阶段只实现 Windows 采集器；Android / macOS / iOS 的采集器随各自平台阶段补齐（P8-T7 / P9-T7 / P10-T8），Dart 侧接口与面板不变。

#### P7.1 采集范围与口径

| 类别 | 指标 | 测量点（埋点位置） | 采样 / 聚合 | 落盘 |
|---|---|---|---|---|
| 启动 | 冷启动总时长 | 原生进程入口（`windows/runner/main.cpp` 记录 QPC）→ 首帧回调 | 每次启动 1 条 | `startup.jsonl` |
| 启动 | 分段：Dart 启动 / 首帧 / 模型就绪 | `main()` 入口、`addPostFrameCallback`、`LlmService.ready` | 每次启动 1 条 | 同上 |
| 启动 | 热启动 | 窗口重新激活 → 首帧 | 每次 1 条 | 同上 |
| 运行 | 帧时间 / 卡顿 | `SchedulerBinding.addTimingsCallback`（build + raster） | 逐帧采集，5 s 聚合（均值 / p95 / 最长 / 卡顿数） | `runtime.jsonl` |
| 运行 | CPU | Windows：`GetProcessTimes` 前后差值 / 墙钟 / 核数（备选 PDH） | 1 Hz（面板打开）/ 0.2 Hz（后台） | 同上 |
| 运行 | 内存 | Windows：`GetProcessMemoryInfo`（WorkingSet + PrivateBytes） | 1 Hz / 0.2 Hz | 同上 |
| 推理 | 首 token 延迟 | `LlmService` 事件：请求发出 → 首个 `TokenEvent` | 每轮 1 条 | `inference.jsonl` |
| 推理 | 吞吐 tok/s | `TokenEvent` 计数 / 时间差（排除首 token） | 每轮 1 条 | 同上 |
| 推理 | 模型加载耗时 | load 开始 / 结束 | 每次加载 1 条 | 同上 |
| 错误 | 未捕获异常 | `FlutterError.onError`、`PlatformDispatcher.instance.onError` | 逐条 | `errors.jsonl` |
| 错误 | 业务与 FFI 错误 | `AppError` 上报 + `llm_shim` 错误串 | 逐条；同错误码 60 s 内合并计数 | 同上 |
| 环境 | 设备与版本 | 启动时 1 次：OS 版本/构建号、CPU 型号与核数、RAM、屏幕、应用版本、模型 id/量化/sha256 前 8 位 | 每次启动 1 条 | `env.jsonl` |

**口径约定**（决定数据能不能用，必须写死在代码注释与文档里）：

- 时长一律用单调时钟（`Stopwatch` / QPC），落盘时附墙钟时间戳仅用于对齐；单位 ms，保留 1 位小数。
- CPU 统一记"占单核百分比"（100% = 单核跑满），避免多核机器口径混乱。
- 内存统一记 MB，同时保留 WorkingSet 与 PrivateBytes（前者含共享页，后者更接近真实占用）。
- 每条记录带 `schema_version`，新增字段只增不改，旧数据仍可解析。

#### P7.2 接口稳定性（换平台实现不动 Dart 与面板）

`core_contract` 只定义抽象，各平台只新增实现：

```dart
abstract interface class DiagnosticsSink {
  void mark(String stage, {Map<String, Object?>? attrs});   // 启动 / 事件打点
  void sample(SampleKind kind, double value);              // CPU / 内存等采样
  void error(Object error, StackTrace? st, {String? code}); // 错误
  MetricsSnapshot snapshot();                              // 面板取数
}

abstract interface class PlatformSampler {                 // 每端一份
  Future<StartupMarks> readStartup();                      // 冷 / 热启动分段
  ProcessUsage readUsage();                                // CPU / 内存
}
```

- Windows 第一阶段用 MethodChannel（实现快、好调）；若实测调用开销超标再换 FFI，**Dart 接口与面板不动**。
- Android 用 `/proc/self/stat` + `/proc/self/status`；macOS / iOS 用 `task_info` / `host_statistics`——都只是新增一个 `PlatformSampler`。
- 推理指标不重复测量：直接消费 `LlmService` 的事件时间戳。

#### P7.3 落盘与导出（离线，无服务端）

| 项 | 规则 |
|---|---|
| 目录 | 桌面 `%LOCALAPPDATA%\<app>\diagnostics\`；移动端应用私有目录 |
| 格式 | JSONL，一行一个事件，UTF-8 |
| 轮转 | 单文件 5 MB 或 10 分钟，文件名带时间戳 |
| 保留 | 总量 ≤ 50 MB 且 ≤ 7 天，按文件时间先删 |
| 写入 | 环形缓冲 + 每 2 s 或 64 KB 批量 append；退出时 flush；崩溃最多丢最后 2 s |
| 导出 | 设置页「导出诊断包」→ zip（近 3 天数据 + 环境信息 + 最近日志，路径与用户名脱敏），用户手动分享；**不做自动上传** |

#### P7.4 应用内监控面板

| 区块 | 展示内容 | 图表形态 |
|---|---|---|
| 启动 | 最近 20 次冷/热启动总时长与分段 | 横向堆叠条形 + 中位数 / P95 |
| 运行 | 近 5 分钟 CPU / 内存 | 双 Y 轴折线（1 s 点，5 s 平滑） |
| 流畅度 | 帧时间分布、卡顿次数 | 直方图（<8 / 8–16 / 16–33 / >33 ms） |
| 推理 | 每轮首 token 与 tok/s | 柱状图 + 趋势线 |
| 错误 | 按类型聚合 | 表格（次数、首次/最近时间、展开看堆栈） |
| 环境 | 设备、版本、模型 | 键值表 + 一键复制 |
| 自查 | 监控自身开销（CPU / 内存 / 写盘速率） | 三个数字，直接回应"会不会很夸张" |

- 图表库用 `fl_chart`（纯 Dart、无原生依赖，模块删除时无需额外清理）。
- 入口：设置 → 诊断（不占主导航）；内部构建可加桌面快捷方式。
- 聚合：1 s 原始点保留 24 h；1 min 聚合保留 7 天；面板只读聚合层，避免长跨度渲染卡顿。

#### P7.5 监控自身开销预算与降级

| 项 | 预算 | 测量方法 | 超标降级 |
|---|---|---|---|
| CPU | 平均 < 0.5% 单核（1 Hz，单次采样 < 1 ms） | 采样函数内 Stopwatch 计时，记录 p95 | p95 > 2 ms 连续 10 次 → 降频到 0.2 Hz |
| 内存 | 常驻 < 8 MB（20k 点环形缓冲） | 开/关监控的 RSS 差值 | 缓冲降到 5k 点 |
| 磁盘 | < 2 MB/小时，总量 ≤ 50 MB | 统计目录增长 | 剩余磁盘 < 200 MB → 只写错误日志 |
| UI | 面板关闭时帧内开销 0；打开时 < 0.5 ms/帧 | 帧时间 AB 对比 | 图表降采样到 1 min 点 |
| 启动 | 监控初始化 < 30 ms | 启动分段中的 `monitor.init` | 改为异步初始化，不阻塞首帧 |

**验证方法**（写入 P7 验收，缺一不可）：

1. **AB 对比**：同机开/关监控各 3 次冷启动 + 5 分钟对话，比较 CPU、内存、帧率、tok/s、启动时长。
2. **自身计时**：采样函数内部计时并在面板展示，可注入"慢采样"验证降级是否真的触发。
3. **长跑**：连续 2 小时，磁盘增长 ≤ 4 MB，RSS 无单调上升。
4. **CI**：fake clock + fake sink 单测聚合、轮转、保留策略（不依赖真实平台）。

#### P7.6 可删除性

- 独立包 `packages/feature_monitor`，导出 `monitorModule`：注册 `DiagnosticsSink`、贡献 `/diagnostics` 路由与导航项。
- 其他模块只认 `core_contract` 的 `DiagnosticsSink`，取不到时退回 `const NoopDiagnostics()` → **删掉模块后所有打点变成空操作，应用照常启动运行**。
- 删除仍按 §1.4 六步；导航项与路由随模块一起消失。
- 埋点残留：`tool/audit_traces.dart` 可列出全部打点位置；保留（no-op）不影响运行，要求彻底清理时按清单人工删除。

#### P7.7 任务清单

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P7-T1 | `core_contract`：`DiagnosticsSink` / `PlatformSampler` / `SampleKind` / `MetricsSnapshot` + `NoopDiagnostics` + `schema_version` | 0.5 | 本地 | 无监控模块时其他模块仍可编译运行 |
| P7-T2 | Windows 启动打点：runner 入口 QPC + MethodChannel 回传 | 1 | 本地 | 冷/热启动分段齐全，分段和 ≈ 总时长（±5%） |
| P7-T3 | Windows CPU / 内存采集（`GetProcessTimes` / `GetProcessMemoryInfo`） | 0.75 | 本地 | 与任务管理器同 1 s 采样偏差 <10% |
| P7-T4 | Dart 采样调度：1 Hz / 0.2 Hz 切换、单调时钟、批量回压 | 1 | 本地 | 空闲与推理中采样都不掉点 |
| P7-T5 | 帧时间与卡顿采集 + 5 s 聚合 | 0.75 | 本地 | 人为制造掉帧，p95 与卡顿数同步上升 |
| P7-T6 | 推理与错误采集（消费 `LlmService` 事件、FlutterError、FFI 错误码、60 s 去重） | 1 | 本地 | 推理指标与 P3 面板一致（±5%）；重复错误只记 1 条 + count |
| P7-T7 | 存储层：JSONL 轮转、保留策略、缓冲写盘、崩溃安全 | 1 | 本地 | 塞入 100 MB 后自动收敛到 ≤50 MB |
| P7-T8 | 监控面板 UI（7 区块、`fl_chart`、读聚合层） | 2 | 本地 | 打开面板 <1 s 出图，滚动不掉帧 |
| P7-T9 | 导出诊断包（zip + 脱敏 + 说明文件） | 0.5 | 本地 | 解压可见近 3 天数据，敏感路径已脱敏 |
| P7-T10 | 开销预算与降级逻辑 + 自身耗时埋点 | 0.75 | 本地 | 注入慢采样后自动降频，面板显示降级状态 |
| P7-T11 | AB 对比验证并记录基线（`docs/perf-baseline.md`） | 0.5 | 本地 | 三项差值均在预算内 |
| P7-T12 | 删除演练：删 `feature_monitor` 后验证 noop 与面板消失 | 0.25 | 本地 | analyze / test / build 全绿，对话不受影响 |
| **P7 验收** | ① 6 类数据齐全（启动/帧/CPU/内存/推理/错误+环境）；② 面板 7 区块可用；③ 开销 AB 对比全部达标（CPU <0.5% 单核、RSS <8 MB、tok/s 降 <2%、启动 <30 ms）；④ 2 小时长跑磁盘 <4 MB；⑤ 导出包可解压且已脱敏；⑥ 删除演练全绿 | | | |

### P8 · Android 铺开（10 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P8-T1 | Android 引擎构建：NDK + CMake，arm64-v8a（可选 x86_64 给模拟器），产出 `.so` | 2.5 | CI | 产出 `libllm_runtime.so`，体积 ≤ 8 MB |
| P8-T2 | `llm_runtime` Android 插件工程：`build.gradle` + `CMakeLists`，只链接预编译 `.so`；`extractNativeLibs=false` | 2 | CI | `flutter build apk` 成功，APK 内含 so |
| P8-T3 | 模型打包：`assets` + `noCompress "gguf"`（或 Play Asset Delivery install-time pack），拷贝到私有目录后按路径 open | 1 | CI/本地 | 首次启动解包 ≤ 5 s，第二次直接 mmap |
| P8-T4 | 内存与降级：低端机检测（总内存 < 6 GB）→ 减半上下文/提示；OOM 兜底 | 1.5 | CI + 真机 | 低端机不闪退，给出明确提示 |
| P8-T5 | `app-android.yml`：ubuntu 构建 AAB/APK、keystore 注入、上传 Release | 1.5 | CI | tag 产出可直装 APK |
| P8-T6 | 真机验证：Win10 用 adb 安装 CI 产物，测 5 轮对话 | 1 | 本地 + 安卓机 | 中端机 ≥5 tok/s，冷启动 ≤8 s |
| P8-T7 | Android 采集器：实现 `PlatformSampler`（`/proc/self/stat`、`/proc/self/status`），沿用 P7 存储与面板 | 0.5 | CI + 真机 | 手机上启动/CPU/内存三类数据落盘，面板可看 |
| **P8 验收** | 中端安卓机（8 GB / arm64）安装后断网对话成功；监控面板能看到本机启动/CPU/内存；AAB 可上传 Play 内部测试轨道 | | | |

### P9 · macOS 铺开（8 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P9-T1 | macOS 引擎构建：CMake（arm64 + x86_64 或 universal），先 CPU 后端 | 1.5 | CI | 产出 `.dylib`/静态库，双架构校验 |
| P9-T2 | `llm_runtime` macOS podspec：静态库链接、资源声明 | 1 | CI | `flutter build macos` 成功 |
| P9-T3 | 签名 + 公证流水线：证书导入、`codesign`、`notarytool submit --wait`、staple | 2 | CI | dmg 通过 Gatekeeper（`spctl -a -vv` 通过） |
| P9-T4 | 验证通道：CI 无法人工点 UI → 明确"谁在什么设备上验"（借用 Mac / 云 Mac / 用户自测） | 1 | mac | 有人签字确认冒烟通过 |
| P9-T5 | dmg 打包（含模型、`models/` 放置、首次启动校验） | 1 | CI | dmg 双击安装可用 |
| P9-T6 | 冒烟：安装、断网对话、卸载 | 1 | mac | 清单全绿 |
| P9-T7 | macOS 采集器：实现 `PlatformSampler`（`task_info` / `host_statistics`），沿用 P7 存储与面板 | 0.5 | CI + mac | 启动/CPU/内存落盘，面板可看 |
| **P9 验收** | dmg 在 macOS 13+ 上双击无拦截、断网对话成功、监控面板可看本机数据；（若走 Metal 则另计） | | | |

### P10 · iOS 铺开（12 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P10-T1 | iOS 静态库构建（device arm64 + simulator），关闭不必要后端控制体积 | 2.5 | CI | `xcodebuild` 链接成功，IPA 体积增量 ≤ 10 MB |
| P10-T2 | 开启 Extended Virtual Addressing entitlement；内存策略（n_ctx 上限、后台释放） | 1 | CI | 真机 20 轮不崩 |
| P10-T3 | 证书与描述文件：Apple 账号、分发证书、App ID、Provisioning Profile、API Key | 2 | CI + 账号 | 能导出可安装的 ipa |
| P10-T4 | TestFlight 流水线：`flutter build ipa` → 上传 → 分发测试组 | 2 | CI | 测试组收到构建 |
| P10-T5 | 模型分发：确认 bundle 内放置与 2 GB/4 GB 限制下的余量；首启校验 | 1 | CI | 安装后断网对话成功 |
| P10-T6 | 真机冒烟 + 审核材料（离线说明、隐私声明、模型许可） | 2 | iPhone | 5 轮对话；材料齐备 |
| P10-T7 | 缓冲（iOS 侧不可控因素最多） | 1 | — | — |
| P10-T8 | iOS 采集器：实现 `PlatformSampler`（`task_vm_info`），沿用 P7 存储与面板 | 0.5 | CI + iPhone | 启动/CPU/内存落盘，面板可看 |
| **P10 验收** | TestFlight 真机断网对话 5 轮不崩；监控面板可看本机数据；审核材料可提交（是否真提审另行决策） | | | |

### P11 · 治理与发布节奏（5 人日）

| 任务 | 内容 | 人日 | 环境 | 完成判据 |
|---|---|---|---|---|
| P11-T1 | 把"分支删代码"固化为 SOP（含每季度演练一次） | 1 | 本地 | 演练记录 |
| P11-T2 | 版本与发布节奏（语义化版本、tag 规范、Release notes 模板） | 1 | CI | 一次完整发版演练 |
| P11-T3 | 离线日志与崩溃采集（本地文件 + 用户手动导出，不做自动上报） | 1.5 | 本地 | 能从日志定位一次人为制造的崩溃 |
| P11-T4 | 模块健康度巡检脚本（依赖违规、体积、测试覆盖、过期 TODO） | 1 | CI | 巡检报告进周会 |
| P11-T5 | 文档同步（方案/计划/README 与实际一致） | 0.5 | 本地 | 交叉引用无死链 |

---

## 4. CI 设计

### 4.1 两条独立流水线（核心解耦）

```
engine-windows.yml ──► Release 预发布资产（llm-engine-win-x64-<ver>.zip，约 5–20 MB）
                              │
                              ▼  scripts/fetch_engine.ps1  /  gh release download
app-windows.yml ──────► flutter build windows ──► 安装包 ──► Release（约 450 MB）
                              ▲
                              └── 从固定 URL 下载模型（sha256 校验，带缓存）
```

| workflow | 触发 | runner | 产物 | 体积 | 备注 |
|---|---|---|---|---|---|
| `ci.yml` | PR / push | ubuntu-latest | 无 | — | 分析、单测、边界校验；最便宜，最先跑 |
| `engine-windows.yml` | `native/**` 变更、手动、发版 tag | windows-latest | 引擎 zip → Release 预发布 | 5–20 MB | 只在引擎变更时跑 |
| `app-windows.yml` | 手动、tag | windows-latest | 安装包 → Release | ≈450 MB | 不依赖引擎源码 |
| `app-android.yml`（P8） | tag | ubuntu-latest | aab/apk → Release | 60–80 MB | 模型可用 AAD 下发 |
| `app-apple.yml`（P9/P10） | tag | macos-latest | ipa / dmg | ≈450 MB | 只在 tag 跑，省 macOS 分钟 |

**为什么不放在一个 workflow 里**：引擎构建 15–30 分钟且几乎不变，应用构建频繁；合并会导致每次都重编 C++，并且任何 Flutter 改动都会让引擎缓存失效。

**交接方式（推荐 Release 资产，而非 artifact）**：artifact 默认 90 天过期、Free 计划仅 500 MB；Release 资产长期可下载、单文件上限 2 GB，且本地开发者用同一条命令获取同一份二进制。

### 4.2 缓存策略

| 内容 | 机制 | key | 失效后果 |
|---|---|---|---|
| Flutter SDK | `subosito/flutter-action` 自带 cache | 版本号 | 重新下载（慢但可恢复） |
| pub 依赖 | `actions/cache` on `~/.pub-cache` | `hashFiles('**/pubspec.lock')` | 重新拉包 |
| llama.cpp 构建目录 | `actions/cache` on `build/llama` | tag + commit + 编译选项 hash | 全量重编（15–30 min） |
| 预编译引擎 | Release 资产（本身即缓存） | 版本号 | 重新构建一次 |
| 模型文件 | `actions/cache` on `models/` | sha256（写在 manifest） | 重新下载 400 MB |
| Gradle / CocoaPods（P8+） | 各自 cache action | lock 文件 hash | 重新解析 |

注意：**缓存 key 必须含编译选项**，否则改了 `-DGGML_AVX2` 会拿到旧产物（这是最常见的"缓存毒化"事故）。

### 4.3 模型文件的获取与分发

| 场景 | 做法 |
|---|---|
| 本地开发 | `scripts/fetch_model.ps1 -Id qwen3-0.6b-q4km` → 下载到 `models/` → 校验 sha256（值写在 `models/manifest.json`，manifest 入库、模型不入库） |
| CI 应用构建 | 同上脚本；`actions/cache` 按 sha256 命中，未命中才下载（约 400 MB，1–3 分钟） |
| CI 单元测试 | 只用 `test_assets/tiny.gguf`（10–30 MB，入库），**绝不下载大模型** |
| 安装包 | `package.ps1` 从 `models/` 拷贝进安装目录；安装包本身发 Release |
| 团队共享 | 模型放内部对象存储/私有 Release；提供 sha256 清单，禁止口头传递文件 |

**硬约束**：GitHub Free 的 artifact 存储 500 MB。因此——引擎 zip 可进 artifact，**安装包与模型一律不进 artifact**。
**禁止**：把 400 MB 模型提交进 git（即使 Git LFS，免费额度也不够反复改动）。

### 4.4 签名落地步骤（按平台可执行）

**Windows（P4 阶段：先不签；P5 预留接入点）**

1. 现状：内测阶段出未签名安装包，README 说明 SmartScreen"仍要运行"的步骤。
2. 要签时：确认主体是否符合 Azure Artifact Signing 的地域要求（组织：美/加/欧/英；个人：仅美/加）。不符合则采购 OV 证书。
3. 证书私钥按 CA/B 规则不可导出 → 用云 HSM（Azure Key Vault / DigiCert KeyLocker）。
4. CI 接入点：`app-windows.yml` 打安装包后调用 `signtool sign /fd sha256 /tr <时间戳>`，凭据走 OIDC 或 secrets。
5. 验证：`signtool verify /pa /v` 通过；首次安装仍有 SmartScreen 提示（声誉需积累），文档中说明。

**Android（P8）**

1. `keytool -genkeypair -keystore upload.jks -alias upload -keyalg RSA -keysize 4096 -validity 10000`。
2. 转 base64 存 `secrets.ANDROID_KEYSTORE_B64`，口令存 `ANDROID_KEYSTORE_PASSWORD` / `ANDROID_KEY_PASSWORD`。
3. CI 里解码为文件、生成 `android/key.properties`，`build.gradle` 读取（**不把口令写进仓库**）。
4. Play App Signing：首次上传后由 Google 托管签名密钥，本地密钥仅作上传密钥。
5. 验证：`apksigner verify --print-certs` 显示证书指纹与预期一致。

**Apple（P9/P10）**

1. 加入 Apple Developer Program（$99/年），创建 App ID（iOS/macOS 各一）。
2. 在 App Store Connect 创建 API Key（Issuer ID / Key ID / `.p8`），三个值进 secrets。
3. 证书与描述文件：优先 fastlane match（证书存私有仓库、加密）；或手动导出 `.p12` + `.mobileprovision` 进 secrets。
4. macOS 公证：`xcrun notarytool submit <dmg> --keychain-profile <profile> --wait`，成功后 `xcrun stapler staple`。
5. 验证：`spctl -a -vv <app|dmg>` 通过；iOS 用 `xcrun altool`/Transporter 上传后 TestFlight 可见。

### 4.5 本地与 CI 的一致性（避免"我这能跑"）

| 项 | 保证方式 |
|---|---|
| 同一份引擎二进制 | 本地与 CI 都通过 `fetch_engine.ps1` 从 Release 拉取，版本号显式固定 |
| 同一份模型 | 都走 `fetch_model.ps1` + sha256 |
| 同一套检查 | 本地 `dart run tool/check_boundaries.dart` 与 CI 的 `check` job 调用同一脚本 |
| 体积口径 | `package.ps1` 与 CI 用同一个统计脚本，输出同一格式报告 |
| 构建命令 | 写进 `scripts/`，本地与 CI 都只调用脚本，不在 workflow 里内联命令 |

### 4.6 CI 无法替代的人工验证（必须保留）

- UI 观感、滚动流畅度、输入法兼容（中文输入法是 Windows/移动端高频坑）。
- 真实机型性能与温度/降频表现。
- 安装/卸载体验、杀软拦截、SmartScreen 提示。
- iOS/macOS 的 Gatekeeper 与真机行为。

---

## 5. 风险与兜底

| # | 阶段 | 风险 | 触发条件（可观测） | 应对方案 |
|---|---|---|---|---|
| R1 | P0 | pub workspace 与 Flutter 版本不兼容 | 根目录 `pub get` 报 workspace 相关错误 | 降级为各包独立 `pubspec` + 根目录脚本批量 `pub get`（半天） |
| R2 | P1 | 模块仍被隐式互相引用 | `check_boundaries` 报违规，或删除演练构建失败 | 违规代码改为走 `core_contract` 接口 + `findOrNull` 降级；补单测锁定 |
| R3 | P2 | llama.cpp 在 MSVC 下编译失败/告警成灾 | 本地或 CI 构建报错 | 固定到已验证的 tag；只开 CPU 后端；关闭 examples/tests；必要时用官方 release 的静态库 |
| R4 | P2 | 推理卡住 UI（掉帧、输入无响应） | 生成时帧率 < 40 fps 或输入延迟明显 | 确认推理在独立 isolate；回调走 `NativeCallable.listener`；分批回调 token |
| R5 | P2 | 内存泄漏 / 重复加载崩溃 | RSS 单调上升；第二次 load 崩溃 | 单例 ctx + 显式 dispose + 引用计数；压测纳入 CI |
| R6 | P3 | 解码速度不达标（<10 tok/s） | 指标面板实测值 | ① 降 `n_ctx`；② 开 AVX512 分支；③ 降档到 270M 模型；④ 减少线程切换开销 |
| R7 | P3 | 中文输出质量差 | 20 条评测 <16 条可读 | 换模型档位（0.6B→1.7B，体积代价大）；改进 chat template；调整采样参数 |
| R8 | P4 | 安装包超体积预算 | `package.ps1` 报告超阈值 | 降模型档位；启用 `--split-debug-info`（仅调试符号，不省运行体积）；压缩资源 |
| R9 | P4 | 杀软误报 / SmartScreen 拦截 | 干净机安装被拦 | 出签名预算决策；或先提供 zip 免安装版 + 图文说明 |
| R10 | P5 | 引擎与应用流水线版本错配 | 应用构建时链接失败/运行崩溃 | 引擎产物带版本号，`fetch_engine.ps1` 必须显式传版本；启动时校验引擎 ABI 版本 |
| R11 | P5 | 缓存毒化（拿了旧编译选项的产物） | 改了选项但行为不变 | 缓存 key 含编译选项 hash；关键发版禁用缓存 |
| R12 | P5 | Free 计划存储/额度打满 | artifact 存储 >500 MB | 产物只发 Release；artifact 只放引擎 zip；定期清理旧 artifact |
| R13 | P8 | Android OOM / 低端机闪退 | 真机日志出现 `OutOfMemory`/被 LMK 杀 | 启动前检测内存；降 `n_ctx`；拒绝加载并提示；避免 32 位 |
| R14 | P8 | AAB base 超限 | Play 控制台上传报体积错误 | 模型改 Play Asset Delivery install-time pack；或降档 |
| R15 | P9 | 无 macOS 设备导致无法验收 | P9 进入第 3 天仍无验证设备 | 提前准备：云 Mac 租用 / 借用设备 / 用户自测；否则 P9 暂停，P10 也不启动 |
| R16 | P9 | 公证失败（签名链/权限） | `notarytool` 返回 invalid | 检查 hardened runtime、entitlements、时间戳；用 `--verbose` 定位 |
| R17 | P10 | iOS 内存被 jetsam | 真机日志 `EXC_RESOURCE` | 限制 `n_ctx`、mmap、后台释放 ctx、避免多模型常驻 |
| R18 | P10 | 审核对"内置大模型"有疑问 | 审核被拒 | 准备离线说明、隐私声明、模型许可文件；必要时改为首次启动下载 |
| R19 | 全阶段 | llama.cpp 上游 API 变动导致升级困难 | 升级时改动波及多处 | 所有 llama 调用只出现在 `llm_shim.c`，升级只改这一个文件 |
| R20 | 全阶段 | 单人开发，P9/P10 与 P5 争抢时间 | 关键路径延期 | 优先保证第一阶段；监控与多平台按 P7→P8→P9→P10 串行，不并行 |
| R21 | P7 | **监控自身开销超标**（用户最担心"占用会不会很夸张"） | AB 对比：CPU 差 >0.5% 单核，或 RSS 差 >8 MB，或 tok/s 降 >2% | 降频到 0.2 Hz、缩缓冲、关图表、必要时默认关闭监控；预算进 CI 回归 |
| R22 | P7 | 指标口径不可跨端比较（时钟/内存统计方式不同） | 同场景两端数据差异 >30% | 固定 `schema_version` 与单位定义；每端各自基线，不做跨端绝对比较 |
| R23 | P7 | 长时间运行写盘把磁盘占满 | 目录 >50 MB 或剩余磁盘 <200 MB | 轮转 + 保留策略；低磁盘只保留错误日志；面板提示用户清理 |
| R24 | P2 | 切换模型时旧 worker 未释放 / 回滚失败 | RSS 持续上涨；切换后对话报错 | 切换串行化；先 dispose 再 load；失败回滚旧模型；20 次切换压测进 CI |
| R25 | P3 | 引入 sqlite 原生库导致体积/构建回归 | 体积报告超预算或 CI 链接失败 | 统一 `sqlite3_flutter_libs`；体积报告单列 sqlite（+2–4 MB）；预算预留 |
| R26 | P3 | 会话明文落盘引发隐私质疑 | 审计/用户提出"聊天被上传" | 明确文档"仅本机、不上传"；提供清空全部；诊断包不含会话；加密列为 D15 |
| R27 | P3.5 | 串行对比被误认为"卡" | 用户反馈对比太慢/无进度 | UI 明确两阶段进度与预计耗时；支持取消；结果标注"串行执行" |
| R28 | 全阶段 | 需求膨胀侵蚀第一阶段工期（已发生 +12 人日） | 第一阶段净人日 32 → 44 | 采用 §6.4 的 MVP 砍法可压回 +4.5 人日；新增需求一律先过"是否进第一阶段"决策 |
| R29 | P2 | Qwen3 主档模板不兼容（b6000 无 `enable_thinking`） | 主档只输出 `<think>` 即 EOS，对话不可用 | 升级 llama.cpp tag 或 shim 显式关闭思考；需重编引擎（依赖 GitHub 网络）；详见 `docs/待办-第一阶段收口.md` §5 |

---

## 6. 时间线与工期结论

### 6.1 甘特概览（单人全职，含 20% 缓冲）

> 阶段变长后，逐周色块难以维护，改为"净人日 + 含缓冲 + 周次区间"；
> 单人串行、不并行仍是所有结论的前提。周次为向上取整的累计值。

| 阶段 | 净人日 | 含 20% 缓冲 | 周次（估算） |
|---|---|---|---|
| P0 骨架 | 4.5 | 5.4 | W1 |
| P1 边界 | 3 | 3.6 | W1–W2 |
| P2 推理层 + 模型目录/切换 | 11.5 | 13.8 | W2–W5 |
| P3 对话 + 选择器 + 会话存档 | 10 | 12.0 | W5–W8 |
| P3.5 模型对比 | 3.5 | 4.2 | W8–W9 |
| P4 安装包 | 3.5 | 4.2 | W9–W10 |
| P5 CI | 6 | 7.2 | W9–W11 |
| P6 收口 | 2 | 2.4 | W11 |
| 第一阶段缓冲/修复 | — | 含在上方 | W11–W12 |
| P7 监控 | 10 | 12.0 | W12–W15 |
| P8 Android | 10 | 12.0 | W15–W18 |
| P9 macOS | 8 | 9.6 | W18–W20 |
| P10 iOS | 12 | 14.4 | W20–W23 |
| P11 治理/发布 | 5 | 6.0 | W23–W24 |

> P5 与 P4 在 W9–W10 有交叠，仅表示"上一阶段收尾测试与下一阶段起步同周"，不是并行开发。

### 6.2 工期结论

| 口径 | 净人日 | 含 20% 缓冲 | 日历工期（单人全职） |
|---|---|---|---|
| **第一阶段（P0–P6，含 P3.5）** | 44 | **53 人日** | **约 11 周**（W1–W12） |
| **监控（P7）** | 10 | **12 人日** | **约 2.5 周**（W12–W15） |
| 多平台（P8–P11） | 35 | **42 人日** | 约 9 周（W15–W24） |
| **交付合计** | **89** | **约 107 人日** | **约 22–24 周**（W1–W24） |

- **第一阶段最小闭环：约 11 周（53 人日）**，交付"干净 Win10 上安装、断网、可对话、指标达标、CI 可复现"，
  并包含**模型切换 + 会话存档 + 模型对比**三项新增能力。
- **相对原计划（8 周 / 39 人日）**：净人日 +12、日历 +3 周（+37%）。增量来源：切换 3.5、存档 5、对比 3.5。
- **若采用 §6.4 的 MVP 范围**：第一阶段净人日 36.5（+4.5），含缓冲约 44 人日，日历约 **9 周**。
- **监控阶段：约 2.5 周（12 人日）**；**含监控与全平台：约 22–24 周（107 人日）**。
- **两人并行（1 Flutter + 1 原生/CI）**：P2 与 P1/P5 并行、P7 与 P8 原生部分并行、P9 与 P10 部分并行，
  全部交付可压到 **15–16 周**，第一阶段可压到 **7–8 周**，监控约 **2 周**。

### 6.3 影响工期的关键变量

| 变量 | 影响幅度 | 说明 |
|---|---|---|
| **有没有 macOS/iOS 真机（或云 Mac）** | ±2–4 周 | 没有设备时 P9/P10 只能"构建成功"而不能"验收可用"，会反复返工 |
| 监控指标能否跨端对齐 | ±1 周 | 各平台 CPU/内存统计口径不同，需逐端建基线；Windows 先行已把风险前移 |
| 人数与分工 | ±6–7 周 | 单人 22–24 周 → 双人 15–16 周；关键在 P2（C++/FFI）、P5（CI）与 P7（监控）能否并行 |
| 目标机型性能 | ±1–2 周 | 若 <10 tok/s，需要降档或做后端优化，可能推翻模型选择 |
| 是否要求 Windows 代码签名 | ±1–3 周 | 采购 + 主体认证有外部等待期，且中国主体路径不同 |
| 模型许可法务确认 | ±1 周 | 若从 Qwen 换 Gemma，需额外法务流程 |
| Apple 账号与审核 | ±2 周 | 账号审批、TestFlight 审核不可控 |
| llama.cpp 首次 CI 构建 | ±0.5 周 | 首次无缓存 15–30 分钟/次，调参期会反复跑 |
| **多模型/存档/对比的范围** | **±2–3 周** | 全量 +12 人日（+3 周）；按 §6.4 砍到 MVP 仅 +4.5 人日（+1 周） |

### 6.4 三项新能力的 MVP 砍法（工期回退方案）

如果必须守住第一阶段 8–9 周，可只做下列最小可用范围，其余移到 P6 之后：

| 能力 | 全量范围 | MVP 范围（建议） | 全量→MVP 省 |
|---|---|---|---|
| 模型切换 | 发现/导入/卸载/切换/回滚/压测（3.5 人日） | 仅 manifest 内多模型切换 + 失败回滚（1 人日） | −2.5 |
| 会话存档 | 落库/列表/搜索/重命名/删除/导出/迁移（5 人日） | 自动保存 + 列表 + 删除 + 强杀恢复（2 人日） | −3 |
| 模型对比 | 串行执行器/并排 UI/指标/历史/导出（3.5 人日） | 串行执行 + 文本并排 + 3 个指标（首 token/tok-s/总耗时）（1.5 人日） | −2 |
| **合计** | **12 人日** | **4.5 人日** | **−7.5** |

被砍掉的部分（导入任意 GGUF、搜索/重命名/导出、对比历史/峰值 RSS/导出）建议排到 P6 之后作为独立小版本，
不要塞回第一阶段。

---

## 7. 开工前检查清单（Day 0 必须备齐）

| # | 项 | 判据 |
|---|---|---|
| 1 | Flutter SDK（stable）+ `flutter doctor -v` Windows 全绿 | 无红叉（Android 相关可暂时忽略） |
| 2 | Visual Studio 2022 + "使用 C++ 的桌面开发" + CMake | 能创建 C++ 空项目并编译 |
| 3 | Windows"开发人员模式"已开启 | 插件符号链接不报错 |
| 4 | GitHub 仓库 + Actions 已启用 | 空 workflow 能跑绿 |
| 5 | 模型下载源与 sha256 清单 | `fetch_model.ps1` 能成功拉到 0.6B 模型 |
| 6 | 一个干净的 Win10 虚拟机（验收用） | 可快照回滚 |
| 7 | 目标测试机（Win10 实体机，记录 CPU/RAM） | 用于性能基线 |
| 8 | 一台安卓机（P8 前） | 可 adb 连接 |
| 9 | macOS 设备或云 Mac 方案（P9 前） | 能登录并有管理员权限 |
| 10 | Apple Developer 账号（P9 前启动申请） | 账号可用（审批有周期） |

---

## 8. 与方案文档的对应关系（避免重复阅读）

| 本文件内容 | 对应方案文档章节 |
|---|---|
| 模块边界、依赖方向 | §2.1–§2.3 |
| 删除不留残链、可选降级 | §2.2（"壳的职责"）与本文件 §1.4–§1.5 的落地细化 |
| llama.cpp / FFI 形态 | §4.1–§4.3 |
| 模型档位与平台体积限制 | §4.4 |
| 验收指标 | §4.5（本文件 P3 直接引用，不重复列） |
| 监控采集范围 / 面板 / 开销预算 | 方案 §7 的 P3 + 本文件 §3 的 P7 |
| runner 能力矩阵 | §5.1 |
| 签名成本与地域限制 | §5.3 |
| 体积构成量级 | §3.5 |
