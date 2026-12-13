import 'package:flutter/foundation.dart';

/// 应用内事件基类。
///
/// 事件只用于"不关心提供方是谁"的异步通知，必须不可变；具体事件在
/// 各模块内定义时带版本后缀（如 `ChatMessageSentV1`）。
@immutable
abstract class AppEvent {
  const AppEvent();

  /// 事件类型标识，用于日志与订阅过滤。
  String get type;
}
