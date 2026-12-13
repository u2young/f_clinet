# 模块裁剪 SOP（分支删代码）

配套文档：`docs/开发计划-Flutter可插拔客户端-第一阶段与多平台.md` §1.4、§1.6。

本仓库不做编译开关、不做注册表、不做 codegen。「可插拔」的落地方式是：
**从 `main` 派生出 `sku/*` 分支，在分支上删代码**，删完仍能编译、能运行。

能这么做的两个前提（由 `tool/check_boundaries.dart` 在 CI 强制）：

1. 模块之间不互相 import，也不互为 pubspec 依赖；
2. 跨模块能力走 `core_contract` 的接口 + `ServiceRegistry.findOrNull` 可选降级。

---

## 1. 删除一个模块的 7 步

以删除 `feature_chat` 为例。

| 步骤 | 操作 | 验证方式 |
|---|---|---|
| 1 | 删除 `packages/feature_chat/` 整个目录 | 目录不存在 |
| 2 | 从根 `pubspec.yaml` 的 `workspace:` 列表里删掉 `packages/feature_chat` | `flutter pub get` 成功（pub workspace 要求成员目录必须存在） |
| 3 | 删除 `apps/shell/pubspec.yaml` 里对应的 path 依赖 | `flutter pub get` 成功 |
| 4 | 删除 `apps/shell/lib/composition_root.dart` 里该模块的 import 与列表元素 | 文件内搜不到 `feature_chat` / `chatModule` |
| 5 | 删除该模块的测试 / golden 文件（若有独立目录） | `flutter test` 无缺失引用 |
| 6 | `dart run tool/check_boundaries.dart` 然后 `flutter analyze` | 退出码 0，0 处违规，0 issue |
| 7 | `flutter build windows --release` | 构建成功，无 `undefined` / `not found` 报错 |

### 不要漏掉的三类残链

1. **壳里的字符串判断**：`if (moduleId == 'chat')`、`case 'chat':` —— 壳里禁止出现，
   导航一律由 `kModules` 生成；
2. **其他模块的 import**：`feature_settings` 若 import 了 `feature_chat`，删 chat 时会一起崩
   （由边界脚本拦截）；
3. **跨模块服务**：删除"能力提供方"（如 `llm_runtime`）后，调用方必须走
   `registry.findOrNull<T>()` 并渲染降级视图，而不是把服务作为构造函数必填参数。

### 删除后的补全动作

- 若被删模块是某个 `RouteSpec(isHome: true)` 的唯一来源：`AppBootstrap` 会自动回退到
  第一个导航项，无需改代码；
- 若删到只剩 0 个模块：壳显示「没有已装配的功能模块」，不崩溃；
- 若删到只剩 1 个模块：自绘导航栏照常工作（未使用 `NavigationRail`，它要求 ≥ 2 项）。

---

## 2. 分支策略

| 分支 | 内容 | 用途 |
|---|---|---|
| `main` | 全模块（chat + settings + 后续 llm） | 主开发线，CI 全绿 |
| `sku/lite` | 从 main 派生，按 §1 删模块 | 轻量发行版；**只做减法，不回合并到 main** |
| `sku/<行业>` | 同上 | 定制版 |
| `release/*` | tag 前冻结 | 出包 |

规则：

- **只允许 `main` → `sku/*` 的单向派生**；
- `sku/*` 上发现的问题，回到 `main` 修好，再重新派生 `sku/*`；**禁止把 `sku/*` 合并回 `main`**，
  否则被删掉的代码会被带回来；
- `release/*` 只从对应 `sku/*` 或 `main` 拉出，不再向下合并。

---

## 3. 裁剪 reviewer 检查清单

- [ ] 全仓 `grep` 被删模块/包名，命中数为 0（例外：文档与 CHANGELOG）；
- [ ] `apps/shell/pubspec.yaml` 无该模块依赖；
- [ ] `composition_root.dart` 只剩期望的模块；
- [ ] `dart run tool/check_boundaries.dart` 退出码 0；
- [ ] `flutter analyze` 0 issue；
- [ ] `flutter build windows --release` 成功，且启动后导航项数量正确；
- [ ] 若删掉的是能力提供方：调用方页面的降级文案可见、无异常日志。
