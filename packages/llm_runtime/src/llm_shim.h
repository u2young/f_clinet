#ifndef LLM_SHIM_H
#define LLM_SHIM_H

#include <stdint.h>

#ifdef _WIN32
#  ifdef LLM_SHIM_BUILD_DLL
#    define LLM_API __declspec(dllexport)
#  else
#    define LLM_API
#  endif
#else
#  define LLM_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct llm_engine llm_engine;

/// 错误码：与 Dart 侧 LlmErrorCode 一一对应，新增只能追加。
typedef enum llm_error_code {
  LLM_OK = 0,
  LLM_ERR_MODEL_MISSING = 1,
  LLM_ERR_MODEL_LOAD = 2,
  LLM_ERR_CONTEXT = 3,
  LLM_ERR_TOKENIZE = 4,
  LLM_ERR_DECODE = 5,
  LLM_ERR_CANCELLED = 6,
  LLM_ERR_BUSY = 7,
  LLM_ERR_INVALID_ARG = 8,
  LLM_ERR_PROMPT_TOO_LONG = 9,
  LLM_ERR_UNKNOWN = 100
} llm_error_code;

/// token 回调：piece 不是以 0 结尾的完整 UTF-8 片段，长度由 length 给出。
typedef void (*llm_token_callback)(const char * piece, int32_t length, void * user_data);

/// 加载模型；失败返回 NULL，并把可读原因写进 err_buf。
LLM_API llm_engine * llm_load(const char * model_path,
                              int32_t n_ctx,
                              int32_t n_threads,
                              int32_t n_batch,
                              char * err_buf,
                              int32_t err_cap);

/// 释放模型与上下文（幂等）。
LLM_API void llm_free(llm_engine * engine);

/// 流式生成；返回 llm_error_code。cancel 后返回 LLM_ERR_CANCELLED。
LLM_API int32_t llm_chat(llm_engine * engine,
                         const char * system_prompt,
                         const char * user_prompt,
                         int32_t max_tokens,
                         float temperature,
                         float top_p,
                         int32_t top_k,
                         uint32_t seed,
                         llm_token_callback callback,
                         void * user_data,
                         char * err_buf,
                         int32_t err_cap);

/// 请求取消当前生成（线程安全，可在另一个 isolate 调用）。
LLM_API void llm_cancel(llm_engine * engine);

/// 是否已加载。
LLM_API int32_t llm_loaded(const llm_engine * engine);

/// 错误码对应的静态文案。
LLM_API const char * llm_error_string(int32_t code);

#ifdef __cplusplus
}
#endif

#endif
