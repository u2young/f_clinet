import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';

/// 对话页（P0 占位）。
class ChatPage extends StatelessWidget {
  const ChatPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const AppPagePlaceholder(
      title: '对话',
      description: '本页面由 feature_chat 模块贡献，用于验证"模块 → 导航 → 页面"的装配链路。',
      items: <String>[
        'P2：接入 llm_runtime（llama.cpp + GGUF），Windows x64 CPU 后端流式输出',
        'P3：会话状态、取消生成、首字延迟等指标回填',
        '模型缺失时通过 registry.findOrNull 降级为提示页，而不是编译失败',
      ],
    );
  }
}
