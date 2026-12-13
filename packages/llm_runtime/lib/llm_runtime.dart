/// 本地推理能力模块对外入口。
///
/// 只导出"加载 / 流式生成 / 取消"所需的最小子集：
/// * [LlmWorker] 是给 UI 层用的高层 API（异步、可取消）；
/// * [LlmEngine] 只在 worker isolate 内使用；
/// * `LlmService` 契约在 P3 才接入，feature 模块不直接 import 本包。
library;

export 'src/bindings.dart' show LlmErrorCode, LlmException, LlmNative;
export 'src/engine.dart' show LlmEngine, LlmParams;
export 'src/isolate_worker.dart' show LlmWorker;
