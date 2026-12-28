import 'dart:async';

import 'package:core_contract/core_contract.dart';
import 'package:flutter/material.dart';

import 'llm_service_impl.dart';

/// 本地推理能力模块。
///
/// 不贡献页面（nav = none），只向容器注册 [LlmService]；
/// 装配点删掉本模块后，对话页拿 null 降级为"未启用"，不会编译失败。
class LlmRuntimeModule implements AppModule {
  const LlmRuntimeModule();

  @override
  String get id => 'llm';

  @override
  String get title => '本地模型';

  @override
  IconData get icon => Icons.memory_outlined;

  @override
  int get order => 30;

  @override
  NavPlacement get nav => NavPlacement.none;

  @override
  List<RouteSpec> get routes => const <RouteSpec>[];

  @override
  void register(ServiceRegistry registry) {
    // 诊断模块先于本模块注册；被裁剪时拿到 null，打点自动退化为空操作。
    final LlmServiceAdapter service = LlmServiceAdapter(
      diagnostics: registry.findOrNull<DiagnosticsSink>(),
    );
    registry.register<LlmService>(service);
    // 同一个适配器同时提供模型目录能力：对话页/对比页通过 findOrNull 取用。
    registry.register<ModelCatalog>(service);
    // 启动即做模型校验（不加载引擎），让对话页一打开就能看到状态。
    unawaited(service.initialize());
  }
}

/// 全项目唯一的推理模块实例，在 composition_root 里被装配。
const AppModule llmRuntimeModule = LlmRuntimeModule();
