# Flutter 可插拔跨平台客户端 + 内置离线小模型 —— 可行性方案

- 版本：v0.2（待评审，用于拍板，不含实现）
- 日期：2026-12-13
- 修订：v0.2 按评审意见调整 —— ① 不做编译开关/注册表，裁剪改为"分支删代码 + 唯一装配点"（§3.3，落地细节见开发计划 §1.3–§1.5）；② 多平台前新增"监控与可观测性"阶段（§7 的 P3）。
- 适用：Windows 10 本地开发 + GitHub Actions 多平台构建；后续扩展 macOS / iOS / Android
- 结论先行：**方案整体可行**，但有两处需要修正预期（见 §0.2）

---

## 0. 一页结论

### 0.1 四个关键判断

| # | 你的设想 | 判断 | 依据要点 |
|---|---|---|---|
| 1 | Flutter 跨平台，Windows 先行 | ✅ 可行 | Windows / macOS 桌面是 Flutter 官方稳定支持的构建目标；**iOS 只能在 macOS 上构建**（官方文档明确 "On macOS only"） |
| 2 | GitHub Actions 承担多平台打包（本地不装环境） | ✅ 可行，但有硬约束 | Windows 产物只能在 `windows-*` runner 构建，Apple 产物只能在 `macos-*` runner 构建，Linux runner 不能交叉编译这两类；macOS runner 单价约为 Linux 的 10 倍 |
| 3 | 可插拔："打包时选功能 → 包更小" | ⚠️ 机制存在，但**"省体积"的收益远小于直觉** | Dart AOT 只裁剪编译期不可达代码；运行时注册表会让全部模块留在产物里。更关键的是：**包体积 90% 以上来自模型文件和原生推理库，Dart 功能代码只占几 MB** |
| 4 | 内置离线小模型 | ✅ 可行，推荐 llama.cpp + GGUF | 已有可用的 Flutter FFI 绑定与五平台原生构建路径；0.5B~0.6B 的 Q4 量化模型约 350–500 MB，Windows 先跑通没有技术障碍 |
| 5 | （隐含）功能模块热插拔 / 运行时代码动态下发 | ❌ 不可行，不要纳入设计 | Flutter 原生端没有"运行时加载 Dart AOT 代码"的能力；iOS 应用审核也禁止下发可执行代码。桌面端同理 |

### 0.2 需要修正的两个预期

1. **"选功能 → 包更小"在 Flutter 上主要省的是 Dart 代码，不是包体积主体。**
   一个全功能 Windows 构建里，Dart AOT 代码通常 3–8 MB，单个功能模块 0.2–1.5 MB；而内置的 0.6B 模型约 400 MB、Flutter 引擎约 15–25 MB。
   → 裁剪的真正价值是：**可测试面更小、启动更快、依赖更少、缺陷面更窄**，以及**决定"是否内置模型 / 内置多大模型"**。若把"包更小"作为主要目标，唯一有效的杠杆是**模型档位**和**原生后端/资源**，不是功能模块数量。
2. **"可插拔"应做成"构建期装配"，不是"运行期插件"。**
   Flutter 生态没有可靠的运行时插件加载机制（无 dart:mirrors、无动态 AOT 模块加载）。因此本方案把"可插拔"定义为：**按分支选择功能集合（删掉即不装配），运行时只看到被选中的功能**。

### 0.3 现在就需要你拍板的三件事

| 决策 | 建议默认值 | 影响 |
|---|---|---|
| 体积预算（Windows 安装包） | ≤ 600 MB（含 0.6B 模型）；另出一个 ≤ 250 MB 的轻量档（270M 模型） | 决定模型档位与是否分档发布 |
| 裁剪机制 | 单壳 + 唯一装配点 + 分支删代码（见 §3.3） | 零 codegen、删除即消失；代价是产物含已装配模块的 Dart 代码（几 MB） |
| 推理引擎封装 | 自建 `llm_runtime` FFI 插件，llama.cpp 固定 tag | 社区包可做 PoC，但产品化不建议长期依赖 |

---

## 1. 范围与前提

### 1.1 本期范围

- 一个 Flutter 桌面应用外壳（Windows 先行），支持"按分支裁剪功能集合"构建。
- 至少两个可插拔功能模块（建议：`chat` 对话页、`settings` 设置页），验证装配契约。
- 一个内置离线小模型推理能力（llama.cpp + GGUF），Windows x64 CPU 后端跑通，UI 流式输出。
- 一套 GitHub Actions 构建矩阵：Windows 安装包 + Android APK/AAB 打通；Apple 双端在后续阶段接入。
- 明确的体积预算、验收指标与 CI 门禁。

### 1.2 非目标（本阶段明确不做）

- 功能模块的运行时热插拔、远程下发代码、热更新 Dart 代码。
- 多模态（图像/语音）推理、RAG/向量库、模型微调。
- Windows ARM64、Linux 桌面。
- 应用商店上架（Windows Store / App Store）的完整流程，仅预留签名与打包路径。

### 1.3 环境前提

- 本地：Windows 10 x64 + Visual Studio 2022（含"使用 C++ 的桌面开发"）+ CMake + Flutter SDK；需开启 Windows"开发者模式"（插件依赖符号链接）。
- 远程：GitHub 仓库（建议 public 起步，标准 runner 免费；private 仓库按分钟计费）。
- Apple 相关：一个 Apple Developer Program 账号（$99/年），否则 iOS/macOS 只能本地自签调试，无法分发。

---

## 2. 整体架构

### 2.1 分层与目录

```
f_clinet/
├─ apps/
│  └─ shell/                     # 唯一应用壳：导航、装配、主题、启动流程
│     ├─ lib/main.dart           # 只做 bootstrap：读装配点 → 构建路由 → 跑 App
│     ├─ lib/composition_root.dart # 【唯一装配点】手写模块清单（增删模块只改这里）
│     └─ windows/ android/ ios/ macos/
├─ packages/
│  ├─ core_contract/             # 契约层：FeatureModule / RouteSpec / 服务接口 / 事件 / 错误类型
│  ├─ core_ui/                   # 设计系统：主题、通用组件、布局骨架
│  ├─ core_platform/             # 平台能力：日志、配置、路径、文件、权限、崩溃上报
│  ├─ feature_chat/              # 功能模块：对话页
│  ├─ feature_settings/          # 功能模块：设置页
│  ├─ feature_monitor/           # 监控模块：采集 / 面板 / 导出（可整包删除）
│  └─ llm_runtime/               # 推理能力：Dart FFI API + 各平台原生工程
├─ native/
│  └─ llama/                     # llama.cpp 固定 tag 的源码/子模块 + C ABI 垫片
├─ tool/
│  └─ check_boundaries.dart      # 依赖方向 / 跨模块 import 校验
└─ .github/workflows/ci.yml
```

**依赖方向（强约束，CI 校验）**

```
feature_* ──► core_contract ◄── apps/shell
    │              ▲
    └──► core_ui / core_platform / llm_runtime（仅通过 core_contract 暴露的接口被使用）
```

- `feature_*` **禁止**互相 import（包括 pubspec 依赖）。
- `feature_*` **禁止**被 `apps/shell` 以外的代码 import（保证裁剪有效）。
- 需要跨功能通信时，只能通过 `core_contract` 里的接口或事件。

### 2.2 模块契约："页面即功能"的具体形态

一个功能模块 = **一个 Dart package**，对外只导出一个 `const` 的 `FeatureModule` 实例。

```dart
// packages/core_contract/lib/src/feature.dart
abstract interface class FeatureModule {
  FeatureId get id;                  // 'chat' / 'settings' / 'llm'
  String get title;                  // 导航栏文案
  IconData get icon;
  int get order;                     // 导航排序
  NavPlacement get nav;              // none | rail | settingsEntry
  List<RouteSpec> get routes;        // 该功能贡献的页面（页面即功能）
  Set<FeatureId> get requires;       // 依赖的其他功能（装配期校验，缺失则启动失败）
  Set<CapabilityId> get provides;    // 向容器注册的能力（如 llm.generate）
  void register(ServiceRegistry s);  // 注册实现（可在 register 里做懒初始化）
}

class RouteSpec {
  final String path;                 // '/chat'
  final Widget Function(BuildContext, GoRouterState) builder;
  final bool isHome;                 // 是否作为默认首页候选
}
```

模块内部结构示例：

```
packages/feature_chat/
├─ pubspec.yaml            # 只依赖 core_contract / core_ui / flutter
└─ lib/
   ├─ feature_chat.dart    # export const chatFeature = ChatFeature();
   └─ src/
      ├─ chat_feature.dart # implements FeatureModule
      ├─ chat_page.dart
      └─ chat_controller.dart
```

**壳的职责（尽量薄）**

1. `bootstrap()`：读取 `kFeatures` → 拓扑排序（按 `requires`）→ 校验依赖闭包 → 逐个 `register()`。
2. 用 `kFeatures.expand((f) => f.routes)` 生成 `go_router` 路由表。
3. 用 `kFeatures.where((f) => f.nav == NavPlacement.rail)` 渲染导航栏；未启用功能不出现在 UI 上，也不占用路由。
4. 统一错误边界、主题、窗口尺寸、日志。

这样"新增一个功能"= 加一个 package + 在装配点加两行，**壳代码其余部分零改动**；删除则反向操作（见开发计划 §1.4）。

### 2.3 解耦三件套：路由 / 依赖注入 / 通信

| 关注点 | 选型 | 理由 | 约束 |
|---|---|---|---|
| 路由 | `go_router` | 声明式、支持深链与 shell route；路由表由注册表生成 | 路径带功能前缀（`/chat/...`），避免冲突；禁止在功能内 `Navigator.push` 到别的功能 |
| 依赖注入 | 轻量 `ServiceRegistry`（自写 ~80 行）+ `Riverpod` | 服务用构造注入便于测试；Riverpod 管 UI 状态，不做服务定位 | 服务接口定义在 `core_contract`；实现只在功能包的 `register()` 里绑定 |
| 通信 | ① 同步：接口调用；② 异步：`AppEventBus`（广播 Stream） | 避免功能间直接引用；事件类型集中定义在 `core_contract` | 事件必须版本化（`ChatMessageSentV1`），禁止传可变对象 |

替代方案：直接用 `get_it` 做服务定位也行，但**接口 + 可选降级**更利于"删掉提供方后调用方仍能运行"（例如 `llm` 模块被删后，对话页取不到 `LlmService` 就显示"未启用"而不是编译失败）。

### 2.4 需要避免的写法（会直接破坏裁剪）

- 在壳里写 `if (featureId == 'chat') ...` 这类字符串分支 → 必须靠清单，不靠判断。
- 用反射/`PackageInfo`/扫描 pubspec 来"自动发现"功能 → Dart 没有可用反射，且会让所有依赖变为可达。
- 功能模块在 `main()` 之前有带副作用的顶层初始化（会阻止 tree shaking 删除）。

---

## 3. "打包时选功能、包更小"：真实机制与取舍

这是本方案最关键、也最容易被想当然的部分。

### 3.1 Flutter / Dart 的真实限制

| 事实 | 含义 | 依据 |
|---|---|---|
| Release 构建走 AOT，编译器做 whole-program tree shaking，**只保留从 `main` 静态可达的代码** | 是否"进包"取决于**编译期可达性**，不取决于是否被 import | Dart AOT 编译模型 |
| 运行时注册表（`Map<String, WidgetBuilder>`、`List<FeatureModule>` 在运行时填充） | 注册表本身是数据，只要它引用了各模块的构造函数，**所有模块都可达 → 一个都裁不掉** | 同上 |
| `const bool.fromEnvironment('F_X')` 在编译期求值为常量 | `if (cond)` 被常量折叠，分支内引用变为不可达 → **真正被裁掉**；这是 Dart 层唯一"零运行时开销、真实减体积"的开关 | `--dart-define` + `fromEnvironment` 语义 |
| 原生插件由 `GeneratedPluginRegistrant` 统一注册，**没有按构建裁剪插件的开关** | 只要 pubspec 里依赖了插件，其原生二进制一定进包；Dart 开关管不到 | Flutter 插件注册机制 |
| `assets` 在 pubspec 中声明即打包，**没有条件资源** | 功能包自带的资源会被打进所有 SKU；`rootBundle` 还会把大文件读进内存 | Flutter 资源打包机制 |
| Dart 的 `deferred as` 延迟加载**只对 web（dart2js/dart2wasm）有效** | 桌面/移动端不能用延迟加载做"按需下载代码" | dart.dev：`dart` 工具除 web 外不支持 deferred loading |
| Flutter 的 deferred components **仅 Android + AAB + Google Play**，且必须整包重传 AAB | iOS/桌面不可用；实现复杂、调试体验差 | Flutter 官方 "Deferred components for Android and web" |
| `flavor` 只是构建配置维度 | **对体积没有任何帮助**，不要指望它 | — |

**一句话**：Dart 层能裁的只有"编译期不可达的 Dart 代码"；原生库和资源必须靠"换依赖集"（多壳）或"换分发方式"（asset pack）才能裁。

### 3.2 方案对比

| 方案 | 真实体积收益 | 实现成本 | 主要坑 | 结论 |
|---|---|---|---|---|
| A. 运行时注册表（把功能全塞进一个 List，运行时按配置过滤） | Dart：0；原生：0；资源：0 | 极低 | **完全裁不掉**，只是 UI 隐藏；"包更小"是错觉 | ❌ 不要用 |
| B. 生成注册表 + `const bool.fromEnvironment` 编译开关 | Dart：省 0.3–6 MB（视功能量）；原生：0；资源：0 | 低（一个 codegen 脚本 + 一条 CI 校验） | 资源无法条件打包；原生插件无法裁；必须保证"只有注册表 import 功能包" | ⏸ 历史备选（v0.2 未采用） |
| C. 多入口 `-t lib/entries/xxx.dart` | 同 B，且每个入口可独立控制 import | 低–中 | 入口多了以后重复 bootstrap 代码；仍需保证入口之外没人 import | ✅ 与 B 等价，按团队习惯选 |
| D. flavor（dev/pro/full…） | 0 | 低 | 常被误当成裁剪手段 | ⚠️ 只用于配置/签名/包名 |
| E. 多壳 app（每个 SKU 一个 app package，各自 pubspec 依赖集） | Dart + 原生 + 资源**都能裁**；真正省体积 | 中–高 | N 份平台工程目录（windows/android/ios）需脚本同步；CI 矩阵变长 | ✅ 当出现"重原生依赖功能"（OCR、语音、第二个推理后端）时再上 |
| F. Android deferred components（AAB 动态功能模块） | 首次安装体积显著下降 | 高 | 仅 Android+Play；必须传 AAB；debug 下不生效；Flutter 不支持增量更新 | ⚠️ 仅当 Android 是主战场且体积超限时考虑 |
| G. 每个功能一个独立 App | 最大 | 极高 | N 个应用商店条目、N 套发版流程 | ❌ 除非商业上确实是多个产品 |
| H. 运行期下发/加载功能代码 | — | — | Flutter 原生端无此能力；iOS 审核禁止 | ❌ 不可行 |

### 3.3 推荐路线（v0.2 已按评审意见定稿）

**单壳 + 全模块装配 + 分支删代码**（不做编译开关，不做生成注册表）：

1. **唯一装配点**：`apps/shell/lib/composition_root.dart` 手写 `const List<AppModule> kModules`。新增模块 = 加两行（import + 列表元素）；删除模块 = 删两行 + 删 pubspec 一行。壳内禁止 `if (moduleId == ...)` 之类的运行期判断。
2. **跨模块只走契约**：能力以 `core_contract` 的接口暴露，调用方用 `registry.findOrNull<T>()` 获取，取不到就降级。因此删掉提供方后调用方照常编译、照常运行（落地清单见开发计划 §1.4–§1.5）。
3. **裁剪 = 分支删代码**：从 `main` 派生 `sku/*` 分支做减法，只单向派生、不回合并；删除后用 `check_boundaries` + `flutter analyze` + `flutter build` 三段验证零残链。
4. **代价要说清**：不做开关意味着产物里始终包含"已装配模块"的 Dart 代码（约几 MB），换来的是零 codegen、零开关矩阵、删除即消失、无需维护构建组合。**"包更小"的真正杠杆仍然是模型档位与原生库，不是模块数量**（结论见 §3.5）。

> 上表方案 B（编译开关 + 生成注册表）保留为历史备选：若将来确实需要"一份代码出多档、且要求 Dart 代码也裁剪"，再引入 codegen，不必现在付这份复杂度。

### 3.4 资源与原生库的裁剪（必须接受的现实）

| 对象 | 能否随开关裁剪 | 可行办法 |
|---|---|---|
| Dart 代码 | ✅ | §3.3 |
| 功能包自带 assets（图标、示例文件） | ❌（同 pubspec 下必打） | 改为"运行时从安装目录读取"或按 SKU 生成 pubspec 资源列表 |
| 第三方原生插件（如某个 OCR SDK） | ❌ | 多壳（方案 E）或 Android asset pack |
| 模型文件（几百 MB） | 不应走 assets | 作为安装包的普通文件分发（§4.4），用路径 + mmap 读取 |
| 推理后端（CUDA/Vulkan） | 部分可 | 构建时选择编译目标，不要"一个 DLL 全后端" |

**这条是"包更小"的真正杠杆**：把模型分成 `none / 270M / 0.6B` 三档，对总包体积的影响（约 ±200 MB）远大于砍掉五个功能模块（约 ±3 MB）。

### 3.5 体积构成实测口径（估算，需在 P1 用真实构建校准）

| 组成 | Windows x64 估算 |
|---|---|
| Flutter 引擎 + 运行时（flutter_windows.dll、icudtl、AOT 快照） | 15–25 MB |
| Dart AOT 应用代码（含 3 个功能） | 3–8 MB |
| 单个功能模块 | 0.2–1.5 MB |
| llama.cpp CPU 后端 DLL | 2–6 MB |
| 模型（Qwen3-0.6B Q4_K_M） | ≈ 400 MB |
| 字体 / 图标 / 其他资源 | 1–5 MB |
| **合计** | **≈ 430–450 MB** |

> 这些数字只用于"量级判断"，P1 必须用 `flutter build windows --release` 的真实产物 + 目录逐项统计替换。Android 端可用 `flutter build appbundle --analyze-size` 拿到精确拆分。

---

## 4. 内置离线小模型工程方案

### 4.1 推理引擎选型对比

| 维度 | llama.cpp（GGUF） | ONNX Runtime GenAI | MediaPipe LLM Inference |
|---|---|---|---|
| Windows 桌面 | ✅ 一等公民（MSVC/CMake，CPU AVX2/AVX512，可选 CUDA/Vulkan） | ✅ 官方支持（Windows x64/arm64） | ❌ 官方仅 Android / iOS / Web |
| macOS | ✅ Metal | ⚠️ 需自行编译/验证 | ❌ |
| iOS | ✅ 静态库 + Metal（社区有成熟 podspec 参考） | ⚠️ 支持较弱，需自建 | ✅ |
| Android | ✅ NDK/CMake，arm64-v8a；GPU 后端需自行编译验证 | ✅ | ✅ |
| 模型格式 | GGUF（单一文件，量化档位齐全 Q2–Q8） | ONNX（多文件目录，需转换 + int4 量化） | `.task`/`.bin`（需转换，模型选择受限） |
| Flutter 集成 | 有多个社区包（`llama_cpp_dart` 覆盖 5 平台；`fllama` 覆盖 Android/iOS） | 无成熟 Flutter 包，需自写 FFI | 有社区包，但平台覆盖不全 |
| 许可 | MIT | MIT | Apache-2.0（但平台限制是硬伤） |
| API 稳定性 | 原生 API 变动频繁，C ABI 需自己包一层 | 官方标注 preview | 官方已转向 LiteRT 方向 |
| 结论 | ✅ **推荐** | 备选（团队已是 ONNX 生态时） | ❌ 因"Windows 先行"直接出局 |

其他被排除的：MLC-LLM / WebLLM（依赖 GPU shader/WebGPU，桌面端不稳、包体大）、PyTorch Mobile（体积与生态都不合适）。

### 4.2 推荐形态：自建薄 FFI 插件

```
packages/llm_runtime/
├─ lib/
│  ├─ llm_runtime.dart          # 对外 Dart API（唯一被 feature 依赖的入口）
│  └─ src/
│     ├─ bindings.dart          # ffi 声明（C ABI）
│     ├─ engine.dart            # 生命周期、加载、生成、取消
│     └─ isolate_worker.dart    # 推理跑在独立 isolate
├─ src/llm_shim.c               # C ABI 垫片，隔离 llama.cpp 头文件变动
├─ windows/CMakeLists.txt       # FetchContent 固定 tag 编译 llama.cpp
├─ android/build.gradle + CMakeLists.txt
├─ ios/llm_runtime.podspec      # 静态库
└─ macos/llm_runtime.podspec
```

**为什么自己包一层而不直接依赖社区包**

- 社区包普遍"跟版本慢、编译开关不可控、后端不全"，出问题时你无法只改一行。
- 你需要控制：量化后端（AVX2/AVX512）、GPU 后端是否编译、DLL 体积、模型 mmap 行为、取消语义。
- C 垫片只暴露 5–8 个函数，llama.cpp 升级时改动被限制在一个文件里：

```c
// src/llm_shim.c（示意，不是实现）
typedef struct llm_ctx llm_ctx;

llm_ctx* llm_load(const char* model_path, int n_ctx, int n_threads, char** err);
int  llm_chat(llm_ctx*, const char* prompt, int max_tokens, float temp,
              void (*on_token)(const char*, void*), void* user, char** err);
void llm_cancel(llm_ctx*);
void llm_free(llm_ctx*);
```

**线程与 UI 模型（关键，否则一定卡顿）**

- 模型加载与生成放在**独立 isolate**（或原生线程），通过 `Stream<String>` 把 token 回传主 isolate。
- 原生回调 → `NativeCallable.listener` → `SendPort`，避免在原生线程直接调用 Dart。
- 支持 `cancel()`：设置原子标志，生成循环每 token 检查。
- 生命周期：`load` 只做一次（缓存 ctx），切换模型时显式释放。

### 4.3 各平台分发包形态

| 平台 | 原生库形态 | 加载方式 | 模型位置 | 备注 |
|---|---|---|---|---|
| Windows | `llm_runtime.dll` + `llama.dll`（CPU 后端先做） | `DynamicLibrary.open`，与 exe 同目录或 `data/` 下 | 安装目录下 `models\xxx.gguf`（普通文件，不进 assets） | MSIX 包内文件只读，可直接 mmap；未签名 exe 会触发 SmartScreen 警告 |
| macOS | `.dylib` 或静态链接进 Framework | 同上 | `Contents/Resources/models/` | 需签名 + 公证（notarization），否则 Gatekeeper 拦截 |
| iOS | 静态库（podspec/SPM） | 符号直接进主二进制 | App bundle 内（只读） | 建议开启 Extended Virtual Addressing entitlement；GPU 走 Metal 时对机型有门槛（fllama 文档以 Apple7 GPU 为最低要求），首次可在 CPU 后端验证 |
| Android | `libllm_runtime.so`（arm64-v8a 为主） | `DynamicLibrary.open('libllm_runtime.so')` | `assets/models/` + `noCompress "gguf"`，或 Play Asset Delivery | 需 `android:extractNativeLibs="false"`；32 位不推荐（地址空间不足） |

### 4.4 模型文件打包与体积控制

| 平台 | 约束 | 应对 |
|---|---|---|
| Windows | 无商店硬限制；但 400 MB 安装包下载体验差，杀软可能扫描慢 | 安装包内置模型；提供"完整版/轻量版"两个安装包；MSIX 或 Inno Setup 均可 |
| Android | 新应用必须用 AAB；**AAB 不支持 OBB 扩展文件**；Play 对 base module 压缩后下载大小有上限（官方 FAQ 当前为 500 MB），全设备累计下载 ≤ 4 GB | 模型放 assets 并 `noCompress`；或使用 **Play Asset Delivery 的 install-time asset pack**（随安装下发，仍属"离线内置"） |
| iOS | App 瘦身后下载体积：iOS < 18 为 2 GB，iOS 18+ 为 4 GB；蜂窝网络下载有提示阈值 | 400 MB 模型安全；若未来上 1.7B（约 1.1 GB）需重新评估；可用 On-Demand Resources 但会破坏"完全离线"体验 |
| 全平台 | 模型许可 | Qwen 系列 Apache-2.0 友好；Gemma 系列受 Gemma Terms 约束，商用分发前需法务确认 |

**工程建议**

1. 模型不进 Flutter `assets`（`rootBundle` 会把整包读进内存，且无法条件打包）。
2. 安装包/安装器负责把 `.gguf` 复制到 `安装目录\models\`，应用只按路径打开。
3. 维护 `models/manifest.json`：模型 id、文件名、sha256、量化、上下文长度、许可标识；启动时校验，缺失则降级到"无模型模式"。
4. 体积预算写进 CI：超过阈值直接失败。

### 4.5 第一阶段示例做到什么程度

**做**

- 一个"对话"页面：输入框 + 流式输出 + 停止按钮 + 清空上下文 + 显示首 token 延迟与 tok/s。
- 引擎：llama.cpp，Windows x64 CPU 后端（AVX2 基线，运行时检测 AVX512）。
- 模型：**Qwen3-0.6B-Instruct，Q4_K_M，约 350–500 MB**（中文可用性与体积的最佳平衡点）；同时验证 **Gemma-3-270M** 作为轻量档（约 200 MB 级）。
- 上下文：`n_ctx = 2048`，`n_threads = min(物理核数-1, 8)`，`mmap` 打开。
- 完全离线：构建时禁用一切网络依赖；验收时断网运行。

**不做**

- 多轮长上下文压缩、工具调用、结构化输出（多模型切换 / 模型对比 / 会话存档见 §4.6）。
- GPU 后端（Vulkan/CUDA/Metal）——第二阶段按平台逐个加。

**验收标准（可量化，P1 结束时逐条打勾）**

| # | 指标 | 目标 |
|---|---|---|
| 1 | 断网冷启动到首 token | 目标机型 ≤ 3 s（模型已在页缓存时 ≤ 1.5 s） |
| 2 | 解码速度 | ≥ 10 tok/s（i5 8 代 / 4 核以上，Q4_K_M） |
| 3 | 生成过程 UI 帧率 | ≥ 55 fps，输入框可交互，可随时取消 |
| 4 | 稳定性 | 连续 20 轮对话、单轮 512 token 不崩、不明显漏 token |
| 5 | 内存 | 常驻 RSS ≤ 模型大小 × 1.5 + 600 MB |
| 6 | 体积 | 安装包 ≤ 600 MB（完整档）/ ≤ 250 MB（轻量档） |
| 7 | 输出质量 | 20 条固定中文 prompt，人工判定 ≥ 16 条"可读、不跑题" |
| 8 | 可复现 | 干净 `windows-latest` runner 上从零构建成功并产出安装包 |

> 指标 1/2/5 是估算区间，必须在你的目标机型上实测后回填，作为后续回归基线。

---

### 4.6 新增能力：模型切换 / 模型对比 / 会话存档

> 背景：内测反馈"测试时不行、也没有聊天记录"。根因是当前包未接模型（对话页为占位），
> 因此这三项按**新增需求**处理，纳入 P2 及后续阶段，不按缺陷修复。

#### 4.6.1 模块边界与依赖方向

| 能力 | 契约（`core_contract`） | 实现归属 | 依赖方向 | 删除后表现 |
|---|---|---|---|---|
| 模型切换 | `ModelCatalog`、`ModelInfo`、`ModelSwitchState` | `llm_runtime`（P2） | `llm_runtime` → `core_contract`（+ 可选 `DiagnosticsSink`） | `feature_chat` 用 `findOrNull` 拿不到 → 隐藏选择器，固定使用 manifest 默认模型 |
| 模型对比 | 无新契约（复用 `ModelCatalog` + `LlmService`），对比结果自存 | **新模块 `feature_compare`**（P3.5） | `feature_compare` → `core_contract` + `core_ui` + `core_platform`；**禁止** import `llm_runtime` / `feature_chat` | 主导航少一个入口；`/compare` 路由随模块消失 |
| 会话存档 | 无新契约（存档是 chat 内部数据） | `feature_chat`（P3） | `feature_chat` → `core_platform`（路径/日志）+ drift/sqlite | 删 chat 模块 → 会话与存档一起消失（符合预期） |

硬约束保持不变：feature 之间不互引、feature 不引 `llm_runtime`、唯一装配点 `composition_root.dart`、
所有跨模块调用走 `core_contract` 接口 + `findOrNull` 降级。

#### 4.6.2 模型切换

**manifest 字段扩展**（`models/manifest.json`，向后兼容：旧字段保留，新字段可缺省）：

| 字段 | 说明 |
|---|---|
| `id` / `file` / `sha256` / `quantization` / `nCtx` / `license` | 既有字段 |
| `displayName` | 展示名（如"Qwen2.5-0.5B 中文轻量"） |
| `tier` | 档位：`tiny` / `light` / `standard` |
| `parametersB` | 参数量（0.5 / 1.7） |
| `sizeBytes` | 文件大小（导入时校验，防止错配） |
| `source` | `bundled`（安装包自带）/ `imported`（用户导入）/ `download`（预留） |
| `family` | `qwen` / `gemma` 等，只用于展示与筛选 |
| `addedAt` / `verifiedAt` | 导入时间与最近一次校验通过时间 |

**流程**（`ModelCatalog` 实现）：

1. 发现：扫描 `<modelsDir>/*.gguf` + manifest 合并，未登记文件标记 `unverified`。
2. 导入：文件选择器 → 复制到 models 目录（临时名）→ 流式 sha256 + 大小校验 → 写 manifest → 原子改名；失败清理临时文件。
3. 卸载：先 `switchTo(其他模型)`，再删文件与 manifest 条目；正在使用的模型禁止删除。
4. 切换：校验 → 释放旧 worker（`dispose`）→ 加载新 worker → 失败则回滚到旧模型并广播错误码
   （`switchFailed` / `rollbackOk` / `rollbackFailed`）；并发切换请求串行化，重复点击直接拒绝。
5. 状态广播：`idle → validating → switching → ready/error`，UI 全程禁用重复操作。

**"未接模型"的根因说明**：当前安装包只带引擎、不带 GGUF；manifest 的 `default` 指向 `tiny-stories`，
在无模型机器上会进入"模型缺失"降级。切换功能上线后，首次启动应引导导入/选择，而不是停在占位页。

#### 4.6.3 模型对比

**结论：默认串行（接力），不做并发加载。**

| 方案 | 内存量级（Windows，0.5B Q4_K_M） | 评价 |
|---|---|---|
| 并发加载两个模型 | 单模型：权重 0.45 GB + KV（n_ctx 2048）≈ 24 MB + 运行时 ≈ 0.6 GB ≈ **1.1–1.3 GB**；双模型峰值 ≈ **2.0–2.4 GB** | 8 GB 机器上叠加 Flutter/系统后余量很小，且现有 `LlmService` 是单会话契约，需要新增多会话 API |
| 串行（推荐） | 任一时刻只驻留 1 个模型，峰值 ≈ **1.1–1.3 GB** | 复用现有契约与 worker 生命周期，失败面最小；代价是对比总耗时 ≈ 两轮之和 |

预算守卫（串行也保留）：切换前读可用物理内存；可用 < 2.5 GB 或模型文件 > 1.5 GB 时拒绝本次对比并给出提示，
避免"对比到一半 OOM"。

**执行流程**：`切换 A → 生成（流式）→ 采集指标 → 释放 → 切换 B → 生成 → 采集指标 → 恢复原模型`。
同一 prompt 使用相同参数（temperature / nCtx / maxTokens），参数快照随结果一起落库，保证可复现。

**记录指标**（两侧各一份）：首 token 延迟、tok/s、总耗时、输出 token 数、模型加载耗时（loadMs）、
峰值 RSS（取 `DiagnosticsSink` 1 Hz 采样的最大值；无监控模块时记 null 并标注）、模型 id 与量化。

**结果留存**：`feature_compare` 自建 `compare.sqlite`（同目录、同 sqlite 原生库），
表 `compare_runs`（prompt、参数快照、两侧指标与文本、创建时间）。
与 `feature_chat` 的 `chat.sqlite` 分开，模块删除互不牵连。

#### 4.6.4 会话存档

**存储选型对比**：

| 方案 | 优点 | 缺点 | 结论 |
|---|---|---|---|
| **SQLite（drift）** | 结构化 schema、索引与全文检索、增量迁移、单文件、崩溃安全（WAL） | 引入 `sqlite3` 原生库（约 +2–4 MB）与 codegen；需要迁移管理 | **推荐**：会话/消息/对比结果都是关系型数据，且要搜索与分页 |
| Hive | 纯 Dart、上手快 | 无 SQL 查询，搜索要全量遍历；迁移与并发写弱 | 不推荐（数据量上千条后检索吃力） |
| JSONL（每会话一文件） | 无依赖、追加写简单、易导出 | 重命名/删除要重写文件；无索引；崩溃易留半行 | 不推荐做权威存储；只适合日志 |

**推荐**：`drift + sqlite3_flutter_libs`，库文件 `<AppPaths.rootDir>/chat.sqlite`（WAL 模式）。
表：`sessions(id, title, model_id, created_at, updated_at, pinned)`、
`messages(id, session_id, role, content, metrics_json, created_at)`、`compare_runs` 见 §4.6.3。

**与监控 JSONL 的关系**（避免两套存储打架）：

- 定位不同：`chat.sqlite` 是**用户数据**（权威、不可丢、用户可删可导出）；`diagnostics/*.jsonl` 是**遥测**（可丢、自动轮转、默认不导出内容）。
- 互不读取：监控面板不读聊天库；聊天页不读诊断文件。
- 导出边界：诊断包**不含**会话内容；会话导出**不含**诊断日志。
- 磁盘预算分开：DB 目标 ≤ 20 MB（万条消息量级）；诊断仍为 ≤ 50 MB / 7 天。

**功能点**：自动保存（发送后 1 s 内落库，流式结束后更新指标）、会话列表按更新时间排序、
重命名、删除（二次确认，级联删消息）、按标题/内容搜索（≥3 字符，LIKE + 索引）、
单会话导出 Markdown/JSON、"清空全部会话"。

#### 4.6.5 验收标准（可判定）

**模型切换**

1. manifest 含 ≥2 个模型时，对话页顶部出现模型选择器；切换成功后下一轮的推理记录 `model_id` 变为新值。
2. 切换中显示进度且重复点击无效；人为把新模型 sha256 改错 → 切换失败并**回滚到旧模型**，提示错误码。
3. 导入一个 ≥100 MB 的 GGUF：sha256 校验通过、列表出现、重启后仍存在；卸载后文件与条目同时消失。
4. 连续切换 20 次，RSS 回落到首次切换后的 ±10%，无崩溃。

**模型对比**

1. 同一 prompt 选 A/B 两个模型 → 两列并排流式输出，两侧 token 数均 >0。
2. 结果表含首 token、tok/s、总耗时、峰值 RSS、loadMs；参数快照与实际请求一致。
3. 串行模式全程仅 1 个 worker 加载：对比期间峰值 RSS < 1.5 GB（0.5B Q4 + n_ctx 2048）。
4. 可用内存不足 2.5 GB 或模型 >1.5 GB 时，拒绝并给出可读提示（不进入半途失败）。
5. 对比记录重启后仍可查，可导出 Markdown 且无乱码。

**会话存档**

1. 发送消息后 1 s 内落库；强杀进程重启，会话标题、消息、模型 id、参数与指标完整。
2. 会话列表按更新时间排序；重命名立即生效；删除后消息级联清除。
3. 搜索"关键词"（≥3 字符）能命中标题或消息内容；无结果时显示空态而非报错。
4. 导出单会话 Markdown 含角色、时间、指标；文件可被外部编辑器正常打开。
5. 清空全部后 `chat.sqlite` 体积回落到 <100 KB；删除 `diagnostics/` 不影响会话；诊断包不含会话内容。

---

## 5. 构建与 CI

### 5.1 runner 能力矩阵（硬约束）

| 目标产物 | ubuntu-latest | windows-latest | macos-latest |
|---|---|---|---|
| Dart 分析/单测/codegen 校验 | ✅ 最便宜 | ✅ | ✅ |
| Android APK / AAB | ✅ 推荐 | ✅ | ✅ |
| Windows exe / MSIX | ❌ | ✅ **唯一选择** | ❌ |
| iOS ipa | ❌ | ❌ | ✅ **唯一选择** |
| macOS dmg / 公证 | ❌ | ❌ | ✅ **唯一选择** |
| 集成测试（Windows 桌面 UI） | ❌ | ⚠️ 可跑但偶发不稳定 | ❌ |

**成本参考（官方计费页，按分钟）**：Linux 2-core $0.006 / Windows 2-core $0.010 / macOS $0.062。
public 仓库的标准 runner 免费；private 仓库按上面的价格扣减额度。
→ 结论：**能用 Linux 跑的（Android、静态检查）绝不放到 Windows/macOS 上跑**；macOS job 只做 Apple 构建，并加严格缓存。

### 5.2 工作流骨架

```yaml
name: ci
on: [push, pull_request]

jobs:
  check:                       # 最便宜，先跑
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: subosito/flutter-action@v2
        with: { channel: stable, cache: true }
      - run: flutter pub get
      - run: dart run tool/check_boundaries.dart        # 依赖方向约束
      - run: flutter analyze
      - run: flutter test

  android:
    runs-on: ubuntu-latest
    needs: check
    steps:
      - # 同上 + java 17 + gradle 缓存
      - run: flutter build appbundle --release
      - uses: actions/upload-artifact@v4

  windows:
    runs-on: windows-latest
    needs: check
    steps:
      - # flutter + cmake 构建 llama.cpp（缓存 build 目录）
      - run: flutter build windows --release
      - run: dart run tool/make_installer.dart          # MSIX / Inno Setup
      - run: dart run tool/check_size.dart --budget=600 # 体积门禁
      - uses: actions/upload-artifact@v4

  apple:
    runs-on: macos-latest
    needs: check
    if: github.ref_type == 'tag'      # 只在打 tag 时跑，省 macOS 分钟
    steps:
      - run: flutter build ipa --release                    # 需要签名 secrets
      - run: flutter build macos --release
      - run: xcrun notarytool submit ... --wait
```

### 5.3 签名与证书

| 平台 | 需要什么 | 成本 | CI 里怎么放 |
|---|---|---|---|
| Windows | 代码签名证书。微软推荐 **Azure Artifact Signing（原 Trusted Signing）**，约 $9.99/月，但**主体地域受限**（组织：美/加/欧/英；个人：仅美/加）；中国大陆主体基本用不了 | $10/月起，或 OV 证书 $200–400/年 | 自签仅适合内部；对外分发必须 CA 证书 + 云 HSM（KeyLocker / Azure Key Vault），因为 CA/B 规则要求私钥不可导出 |
| Android | 上传密钥（keystore）+ Play App Signing | 免费 | keystore 以 base64 存 `secrets.ANDROID_KEYSTORE_B64`；`key.properties` 在 CI 动态生成；发布用 service account JSON |
| iOS / macOS | Apple Developer Program + 分发证书 + provisioning profile + 公证 | **$99/年** | App Store Connect API Key（Issuer ID / Key ID / `.p8`）存 secrets；用 `xcodebuild -exportArchive` 或 fastlane 签名；macOS 公证用 `notarytool` |

> 现实提醒：Windows SmartScreen 的"未知发布者"警告**不会因为签名立刻消失**，需要积累声誉；未签名的 exe 在部分国产杀软下还可能被误报。若第一阶段只做内部试用，可以先用"压缩包 + 使用说明"过渡。

### 5.4 产物与发布渠道

| 平台 | 产物 | 渠道 |
|---|---|---|
| Windows | `*-setup.exe`（Inno）或 `.msix` | GitHub Releases（首选，免费）/ 官网 / Microsoft Store（需 MSIX + 商店签名，可免自签） |
| Android | `.aab`（Play）/ `.apk`（内测直装） | Play 内部测试轨道 / GitHub Releases / 国内应用商店 |
| iOS | `.ipa` | TestFlight → App Store |
| macOS | `.dmg`（已签名+公证） | GitHub Releases / 官网 |

**CI 存储注意**：GitHub Free 的 artifact 存储只有 500 MB。**不要把 400 MB 的安装包当 artifact 反复上传**，否则一次就爆。做法：模型文件在 CI 中从固定 URL 下载并缓存（不进 artifact）；产物发到 Release 而不是 artifact。

---

## 6. 本地开发与验证流程

### 6.1 Windows 10 本地跑起来（P1 目标）

```powershell
# 一次性准备
# 1) Visual Studio 2022 + "使用 C++ 的桌面开发" + CMake
# 2) Flutter SDK（stable），加入 PATH
# 3) 设置 → 隐私和安全性 → 开发者选项 → 开发人员模式（插件符号链接需要）
flutter doctor -v          # 确认 Windows toolchain 全绿
flutter config --enable-windows-desktop

# 日常
flutter pub get
flutter run -d windows
flutter build windows --release
```

llama.cpp 原生库编译（第一次会下载源码，之后走缓存）：

```powershell
cmake -S native/llama -B build/llama -G "Visual Studio 17 2022" -A x64 `
      -DGGML_AVX2=ON -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_CURL=OFF
cmake --build build/llama --config Release
```

### 6.2 模块组合怎么测（低成本、可自动化）

| 层次 | 手段 | 覆盖什么 |
|---|---|---|
| 契约层 | 纯 Dart 单测：对每个功能包断言 `id/requires/routes` 合法、路由 path 不重复、`requires` 闭包完整 | 装配错误在编译期/单测期暴露 |
| 组合层 | 对 `main` 与 `sku/lite` 两个分支各跑一遍 `flutter test` | 删除模块后的初始化与降级逻辑 |
| 引擎层 | `dart test` 直接 FFI 加载 DLL + **10–30 MB 的 toy 模型**，断言能出 token、能取消、能重复加载 | 不需要 UI、不需要大模型，可在 Linux runner 跑（用 Linux 版库） |
| UI 层 | Windows 上 `flutter test integration_test -d windows`，只测 3 条主链路（启动、发一条消息、切设置） | 真实渲染与交互 |
| 体积层 | `tool/check_size.dart` 比较 `main` 与 `sku/*` 分支产物 | 删模块是否真的减体积（防回归） |

### 6.3 裁剪收益的本地验证（分支删代码口径）

```powershell
# main：全模块
flutter build windows --release
(Get-ChildItem build/windows/x64/runner/Release -Recurse | Measure-Object Length -Sum).Sum / 1MB

# 切到 sku/lite（已按开发计划 §1.4 六步删掉 llm 相关代码）
git switch sku/lite
flutter build windows --release
(Get-ChildItem build/windows/x64/runner/Release -Recurse | Measure-Object Length -Sum).Sum / 1MB
```

两次产物的差值，就是"删模块"的真实收益——**大概率只有几 MB**。这个实测数字建议直接写进立项结论，避免团队对"包更小"产生错误预期。

---

## 7. 分阶段落地路线

> 每阶段都以"可验收的产出"结束；不通过退出标准不进下一阶段。

### P0 · 骨架与契约（产出：可运行的壳 + 2 个空功能 + CI 绿灯）

- monorepo（Dart pub workspace 或 melos）、`core_contract`、`feature_chat`、`feature_settings`。
- 唯一装配点 `composition_root.dart` + `check_boundaries.dart` 依赖校验脚本。
- CI：`check`（Linux）+ `windows` 两个 job 跑通，产出 Windows zip。
- **退出标准**：`flutter run -d windows` 能看到两个页面；从装配点删掉一个模块后，导航与路由同步消失且构建通过；CI 全绿。
- **风险**：Windows 环境配置（VS C++ 组件、开发者模式）是新手最容易卡住的地方，建议先写一页 team setup checklist。

### P1 · Windows 最小闭环（产出：可安装、可离线对话的 exe）

- `llm_runtime` 插件：Windows CPU 后端 + C 垫片 + isolate 流式输出 + 取消。
- 模型：Qwen3-0.6B Q4_K_M；`models/manifest.json` + sha256 校验。
- 安装包（Inno Setup 或 MSIX），模型随包安装到 `安装目录\models\`。
- **多模型切换**（`ModelCatalog`：发现/导入/卸载/切换与回滚，见 §4.6.2）。
- **会话存档**（`chat.sqlite`：自动保存、列表、重命名/删除、搜索、导出，见 §4.6.4）。
- 体积门禁 + 引擎层 CI 测试（toy 模型）。
- **退出标准**：§4.5 的 8 条全部通过；断网可用。
- **风险**：解码速度不达标（老 CPU）→ 预案：降低 `n_ctx`、开启 AVX512 分支、或下探到 270M 模型；杀软误报 → 预案：签名或先内测。

### P2 · 裁剪产品化（产出：2–3 条 SKU 分支的稳定出包流程）

- 明确 SKU 定义（full / lite / 行业定制版），每档的功能、模型、安装包体积。
- 把"从 `main` 派生 `sku/*`、按六步删代码、三段验证"固化为 SOP（见开发计划 §1.4）。
- 若出现"重原生依赖"的功能（OCR/语音/第二个后端），评估升级到**多壳（方案 E）**。
- **模型对比**：新增可删除模块 `feature_compare`（同一 prompt 串行跑 A/B，并排展示与指标留存，见 §4.6.3）。
- Windows 代码签名落地（或明确"内测阶段不签"）。
- **退出标准**：每个 SKU 分支一条命令出包；产物可追溯到 commit；体积回归自动拦截。
- **风险**：SKU 分支漂移（改了 main 忘了同步）—— 规定 sku 分支只做减法、按月重新派生，不双向合并。

### P3 · 监控与可观测性（产出：可采集、可看、可导出、可删除的监控模块）

- 采集：启动分段（冷/热）、帧时间与卡顿、CPU、内存、推理首 token 与 tok/s、错误与异常、设备与版本。
- 落盘：本地 JSONL 分片（5 MB 轮转，总量 ≤50 MB / 7 天），不依赖服务端；支持一键导出脱敏诊断包。
- 可视化：应用内"设置 → 诊断"面板，7 个区块（启动、CPU/内存、帧时间、推理、错误、环境、监控自身开销）。
- 开销预算：CPU <0.5% 单核、常驻内存 <8 MB、磁盘 <2 MB/小时、监控初始化 <30 ms，超标自动降频/缩缓冲。
- **退出标准**：开关监控的 AB 对比全部达标；2 小时长跑磁盘增长 <4 MB；删掉该模块后应用照常运行（打点降级为 no-op）。
- **风险**：监控自身开销被质疑 —— 用 AB 数据回应；各平台 CPU/内存口径不一致 —— 每端各建基线，不做跨端绝对值比较。

### P4 · Android（产出：可安装的 AAB/APK，手机端可对话）

- `llm_runtime` Android 构建（NDK/CMake，arm64-v8a，先 CPU 后端）。
- 模型：`assets` + `noCompress`，或 Play Asset Delivery install-time pack。
- 适配：后台切换、内存压力、低端机降级（上下文减半 / 拒绝加载并提示）。
- 监控：补 Android 采集器（复用同一套接口与面板）。
- **退出标准**：中端机（8 GB RAM、arm64）≥ 5 tok/s；冷启动 ≤ 8 s；监控面板可见本机数据；AAB 通过 Play 内部测试。
- **风险**：Android 内存限制与 OOM；base module 500 MB 上限；GPU 后端碎片化（Vulkan 驱动差异大，先不碰）。

### P5 · Apple 双端（产出：TestFlight 可测的 ipa + 已公证的 dmg）

- macOS：`flutter build macos` + 签名 + 公证；Metal 后端（可选，先 CPU 也能跑）。
- iOS：静态库接入、Extended Virtual Addressing、Metal 可选、App Store 私有测试。
- 监控：补 macOS / iOS 采集器（`task_info` / `task_vm_info`），接口与面板不变。
- **退出标准**：iOS 真机（≥ 4 GB RAM 机型）可完成 5 轮对话不崩；macOS dmg 双击无 Gatekeeper 拦截；两端监控可看本机数据。
- **风险**：macOS runner 成本（10× Linux）；iOS 审核对"内置大模型"的关注点（需说明离线能力、无内容合规问题）；模型许可（若换 Gemma 需法务确认）。

### P6 · 稳定性与发布

- 崩溃上报（可离线缓存、用户可选开启）、模型完整性校验、灰度发布、版本迁移。
- 基于 P3 的监控数据做版本间性能回归（启动、tok/s、内存）。
- 可选：模型热更新（从"完全离线"变成"首次联网下载"——**这会改变产品定位，需单独决策**）。

---

## 8. 风险登记表

| # | 风险 | 影响 | 概率 | 应对 |
|---|---|---|---|---|
| R1 | 团队对"裁剪能省多少体积"预期过高 | 中期返工、信任受损 | 高 | 在 P0 就用 `main` 与"删模块分支"实测差值，写进结论 |
| R2 | llama.cpp 上游 API 频繁变动 | 升级成本高、构建断裂 | 高 | 固定 tag + C 垫片隔离；每季度评估一次升级 |
| R3 | Windows 老 CPU 无 AVX2 / 性能不达标 | 体验差 | 中 | 运行时 CPU 特性检测 + 多版本 DLL；或下探 270M 模型 |
| R4 | 模型许可与商用分发冲突（Gemma） | 法务风险 | 中 | 优先 Qwen（Apache-2.0）；换模型前过法务 |
| R5 | Android base module 超 500 MB | 无法上架 | 中 | 用安装时 asset pack；或降档到 270M |
| R6 | iOS 内存被 jetsam 杀掉 | 闪退 | 中 | 限制 `n_ctx`、mmap、避免同时驻留多模型 |
| R7 | 未签名 exe 被 SmartScreen/杀软拦截 | 用户装不上 | 高（对外分发时） | 尽早上签名；国内主体走 OV + 云 HSM |
| R8 | GitHub Free artifact 500 MB 上限被模型撑爆 | CI 失败 | 高 | 模型不进 artifact；产物发 Release |
| R9 | macOS runner 分钟消耗过快 | 成本 | 中 | Apple job 只在 tag 触发 + 全量缓存 |
| R10 | 功能间隐式耦合（有人在 feature 里 import 另一个 feature） | 裁剪失效、循环依赖 | 中 | CI import 检查 + code review 规则 |
| R11 | 社区 Flutter 推理包停更 | 阻塞 | 中 | 自建插件（本方案已内置该结论） |
| R12 | 双模型并发导致内存峰值过高 | 8 GB 机器 OOM/被系统杀 | 中 | 默认**串行对比**；并发仅作为 ≥16 GB 机器的可选开关；加载前做可用内存守卫 |
| R13 | 切换模型时 worker 未释放 / 回滚失败 | RSS 持续上涨、对话不可用 | 中 | 切换流程串行化 + 失败回滚 + 20 次切换压测纳入 CI |
| R14 | 引入 sqlite 原生库导致构建/体积回归 | 体积超预算、CI 链接失败 | 中 | 统一用 `sqlite3_flutter_libs`；体积报告单列 sqlite；预算按 +4 MB 预留 |
| R15 | 会话内容明文落盘引发隐私顾虑 | 用户/审计质疑 | 中 | 默认明文 + 明确文档说明；提供"清空全部"；导出前提示；加密列为后续决策 |
| R16 | 存档 schema 迁移做错导致历史丢失 | 升级后会话为空 | 中 | drift 迁移测试（v1→v2 保留数据）；升级前自动备份 `chat.sqlite` 一份 |
| R17 | llama.cpp b6000 模板不识别 Qwen3 的 `enable_thinking`，主档只输出 `<think>` 即 EOS | Qwen3 对话无可见正文；20 token 内结束 | 高（主档） | 升级引擎 tag 或 shim 显式 `enable_thinking=false`；触发条件与修复步骤见 `docs/待办-第一阶段收口.md` §5 |

---

## 9. 待你拍板的决策清单

| # | 决策项 | 选项 | 建议 | 影响 |
|---|---|---|---|---|
| D1 | Windows 安装包体积预算 | 250 MB / 600 MB / 1.2 GB | **600 MB**（内置 0.6B） | 决定模型档位 |
| D2 | 模型档位 | 270M / 0.6B / 1.7B | **0.6B 为主，270M 为轻量档** | 体积、中文质量、移动端可行性 |
| D3 | 裁剪机制 | 单壳+开关 / 多壳 / deferred components | **单壳+开关** | 实现成本与体积收益 |
| D4 | 推理封装 | 社区包 / 自建 FFI 插件 | **自建** | 长期维护成本 |
| D5 | 首期功能清单 | 对话 / 设置 / 你补充的行业功能 | **对话 + 设置**（先把契约跑通） | 首批工作量 |
| D6 | 仓库与包管理 | 单仓 pub workspace / melos / 多仓 | **单仓 + pub workspace** | CI 复杂度 |
| D7 | 路由与状态 | go_router + Riverpod / 其他 | **go_router + Riverpod** | 团队熟悉度 |
| D8 | 分发渠道 | GitHub Releases / 商店 / 官网 | **Releases 起步，商店后置** | 签名与审核成本 |
| D9 | 签名预算 | 先不签 / Windows 证书 / Apple 账号 | **先 Apple $99；Windows 内测阶段暂缓** | 对外分发的可信度 |
| D10 | "离线"的定义 | 全程离线 / 允许联网更新模型与上报 | **第一阶段全程离线** | 影响架构（是否要下载器/更新器） |
| D11 | 是否需要 Windows ARM64 / Linux | 是 / 否 | **暂时否** | 构建矩阵规模 |
| D12 | 监控面板可见性与保留期 | 仅内部构建 / 全部用户可见；保留 7 天 / 30 天 | **全部可见但收在"设置→诊断"；保留 7 天且 ≤50 MB** | 支持成本、隐私与磁盘占用 |
| D13 | 模型对比执行方式 | 并发双加载 / 串行接力 | **串行**（并发仅 ≥16 GB 可选，默认关闭） | 内存峰值与实现复杂度 |
| D14 | 会话存档存储 | SQLite(drift) / Hive / JSONL | **SQLite（drift + sqlite3_flutter_libs）** | 检索能力、体积（+2–4 MB）、迁移成本 |
| D15 | 会话是否加密 | 明文 / 加密（SQLCipher） | **v1 明文**，文档声明并提供清空；加密后置 | 实现成本与密钥管理 |
| D16 | 模型导入范围 | 白名单（manifest 登记）/ 任意 GGUF | **任意 GGUF + 强制 sha256 与大小校验**（白名单仅用于推荐位） | 灵活性 vs 兼容性风险 |

---

## 10. 附：关键依据与参考来源

| 主题 | 来源 |
|---|---|
| Flutter 延迟组件：仅 Android + web，需 AAB，不支持增量更新 | <https://docs.flutter.dev/perf/deferred-components> |
| Dart `deferred` 加载：`dart` 工具除 web 外不支持 | <https://dart.dev/language/libraries> |
| Flutter 平台支持：iOS 只能在 macOS 构建 | <https://docs.flutter.dev/platform-integration> |
| iOS 开发环境要求（Xcode / macOS） | <https://docs.flutter.dev/platform-integration/ios/setup> |
| GitHub Actions 计费：Linux $0.006 / Windows $0.010 / macOS $0.062 每分钟；public 仓库标准 runner 免费；Free 计划 artifact 存储 500 MB | <https://docs.github.com/en/billing/concepts/product-billing/github-actions> |
| Android App Bundle：不支持 OBB；base module 压缩下载上限与 4 GB 总量 | <https://developer.android.com/guide/app-bundle/faq> |
| Apple 体积限制：iOS <18 为 2 GB，iOS 18+ 为 4 GB；按需资源 | <https://developer.apple.com/help/app-store-connect/reference/on-demand-resources-size-limits/> |
| Windows 代码签名选项：Azure Artifact Signing ~$9.99/月，地域限制 | <https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/code-signing-options> |
| MediaPipe LLM Inference 平台：Android / iOS / Web | <https://ai.google.dev/edge/mediapipe/solutions/genai/llm_inference> |
| ONNX Runtime GenAI（preview） | <https://onnxruntime.ai/docs/genai/> |
| llama.cpp（GGUF，MIT） | <https://github.com/ggml-org/llama.cpp> |
| Flutter 侧 llama.cpp 绑定（跨 5 平台） | <https://pub.dev/packages/llama_cpp_dart> |
| Flutter 侧 llama.cpp 绑定（Android/iOS） | <https://pub.dev/packages/fllama> |

> 说明：文中所有体积/性能数字标注为"估算/量级"的，必须在 P1 用真实构建与目标机型实测后替换为实测值，再作为长期基线。
