/// 监控模块对外入口：只暴露 const 模块实例。
///
/// 整包删除时，其它模块通过 `findOrNull<DiagnosticsSink>()` 拿到 null 并
/// 退回 `NoopDiagnostics`，应用照常启动运行。
library;

export 'src/monitor_module.dart' show monitorModule;
