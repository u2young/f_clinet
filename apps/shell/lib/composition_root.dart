import 'package:core_contract/core_contract.dart';
import 'package:feature_chat/feature_chat.dart';
import 'package:feature_monitor/feature_monitor.dart';
import 'package:feature_settings/feature_settings.dart';
import 'package:llm_runtime/llm_runtime.dart';

/// ★ 全项目唯一装配点。
///
/// 新增模块：加一行 import + 一个列表元素（以及 pubspec 一行依赖）。
/// 删除模块：删同样的三处（完整 7 步见 `docs/branch-trim-sop.md`）。
///
/// 壳的其他任何位置都不允许出现 `if (moduleId == ...)` 这类判断，
/// 否则删除模块后会留下残链。
const List<AppModule> kModules = <AppModule>[
  chatModule,
  settingsModule,
  // 诊断采集先于推理模块注册，推理模块才能在装配期拿到 sink。
  monitorModule,
  llmRuntimeModule,
];
