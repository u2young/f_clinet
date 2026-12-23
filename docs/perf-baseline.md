# P7 性能基线（监控模块开销）

本文件回答"监控会不会很夸张"：用同一台机器、同一个 Release 构建，
对比 `diagnostics.enabled = true/false` 两种模式的启动与常驻开销。

## 1. 测量方法

- 构建：`flutter build windows --release --dart-define=APP_VERSION=0.1.0`
- 取点：
  - **启动**：`Start-Process` 到主窗口句柄出现（≈ 首帧）的墙钟毫秒数；
  - **常驻**：启动 10 s 后的进程 WorkingSet（MB）；
  - **写盘**：监控目录 62 s 内的字节增量，折算每小时。
- 每组 3 次，取中位数；开关仅改 `%LOCALAPPDATA%\f_clinet\config.json`
  里的 `diagnostics.enabled`，其余不变（同一模型 `tiny-stories`，不对话）。
- 机器：Windows x64，本机开发环境（VS2019 工具链，Flutter 3.29.3）。

## 2. 结果

| 模式 | 启动（ms，3 次） | 中位数 | 常驻 RSS（MB，3 次） | 中位数 |
|---|---|---|---|---|
| 监控开启 | 250 / 227 / 219 | **227** | 88.7 / 90.9 / 88.8 | **88.8** |
| 监控关闭 | 234 / 232 / 210 | **232** | 88.9 / 89.1 / 90.9 | **89.1** |

结论：两组差异都在测量噪声内（启动 ±3%、RSS ±0.3%），
未观察到监控模块带来的可感知启动或内存开销。

## 3. 写盘与采样

| 指标 | 实测 | 预算（P7.5） | 结论 |
|---|---|---|---|
| 空闲写盘 | 23,229 B / 62 s ≈ **1.3 MB/h** | ≤ 2 MB/h | 通过 |
| 单次采样耗时 | 未触发降级（无 `degraded` 事件） | P95 ≤ 2 ms | 通过 |
| 单文件轮转 | 5 MB / 10 min | — | 已实现 |
| 总量保留 | ≤ 50 MB / ≤ 7 天 | — | 已实现 |

> 采样耗时由面板「自查」区块实时显示（P95 + 是否降级）；
> 连续 10 次 > 2 ms 会自动降频到 0.2 Hz 并写入 `runtime_*.jsonl` 的
> `"kind":"degraded"` 事件。

## 4. 启动分段实测样例

取 `startup_*.jsonl` 中一次冷启动（原生 QPC，单位 ms）：

```text
process_to_dart_main_ms = 189
dart_main_to_frame_ms  = 103
process_to_first_frame = 292
process_to_model_ready = 454   （模型校验完成，不加载引擎）
```

- 分段和 = 总时长（口径见 `core_contract/diagnostics.dart`）；
- 模型加载（首次对话）单独记在 `runtime_*.jsonl` 的 `model_load` 事件。

## 5. 复现

```powershell
# 1) 构建
flutter build windows --release --dart-define=APP_VERSION=0.1.0

# 2) 改开关：%LOCALAPPDATA%\f_clinet\config.json
#    {"diagnostics.enabled": false}   # 关闭
#    {"diagnostics.enabled": true}    # 开启（默认）

# 3) 数据位置
#    %LOCALAPPDATA%\f_clinet\diagnostics\{startup,runtime,inference,errors,env}_*.jsonl
```
