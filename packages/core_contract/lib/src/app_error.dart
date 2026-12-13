/// 全局错误码。UI 与日志只依赖这里，不依赖具体实现包的异常类型。
enum AppError {
  unknown('APP-0000', '未知错误'),
  configMissing('APP-0100', '配置缺失'),
  configInvalid('APP-0101', '配置格式错误'),
  modelMissing('APP-0200', '未找到模型文件'),
  modelCorrupted('APP-0201', '模型文件校验失败'),
  engineUnavailable('APP-0300', '推理引擎不可用'),
  engineInitFailed('APP-0301', '推理引擎初始化失败'),
  generationFailed('APP-0302', '生成失败'),
  generationCancelled('APP-0303', '生成已取消'),
  permissionDenied('APP-0400', '权限不足'),
  ioFailure('APP-0401', '文件读写失败');

  const AppError(this.code, this.message);

  /// 稳定错误码，可用于日志检索与用户反馈定位。
  final String code;

  /// 面向用户的中文描述。
  final String message;
}

/// 带错误码的异常基类。
class AppException implements Exception {
  const AppException(this.error, [this.detail]);

  final AppError error;

  /// 补充信息（不面向最终用户展示）。
  final String? detail;

  @override
  String toString() {
    final String suffix = detail == null ? '' : '：$detail';
    return 'AppException(${error.code} ${error.message})$suffix';
  }
}
