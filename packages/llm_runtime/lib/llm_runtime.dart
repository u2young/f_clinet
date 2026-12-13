/// 本地推理能力模块对外入口。
///
/// 上层（shell / feature）只通过契约层的 [LlmService] 使用本地模型，
/// 不直接依赖本包；本包仅导出模块实例与少量调试用类型。
library;

export 'src/bindings.dart' show LlmErrorCode, LlmException, LlmNative;
export 'src/engine.dart' show LlmEngine, LlmParams;
export 'src/isolate_worker.dart' show LlmWorker;
export 'src/llm_runtime_module.dart' show LlmRuntimeModule, llmRuntimeModule;
export 'src/llm_service_impl.dart' show LlmServiceAdapter;
export 'src/model_manifest.dart' show ModelManifest, ModelManifestEntry;
