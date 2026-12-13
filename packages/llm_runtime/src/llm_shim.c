// C ABI 垫片：把 llama.cpp 的 C++ 实现收在一个 DLL 里，Dart 只认识这里的
// 6 个函数。约束：
// 1. 不向 Dart 暴露 llama.h 的任何类型/枚举，错误码只在本文件与 Dart 侧同步；
// 2. 生成是同步阻塞的，取消通过另一个线程写原子标记实现（Dart 主 isolate
//    直接调用 llm_cancel，不需要 worker isolate 参与）；
// 3. 所有可分配资源都在返回前释放，异常路径必须返回明确错误码。

#include "llm_shim.h"

#include "llama.h"

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
typedef long LONG;
#endif

struct llm_engine {
  struct llama_model * model;
  struct llama_context * ctx;
  const struct llama_vocab * vocab;
  int32_t n_ctx;
  int32_t n_batch;
  volatile LONG busy;
  volatile LONG cancel_requested;
};

static volatile LONG g_backend_users = 0;

static void set_error(char * buf, int32_t cap, const char * message) {
  if (buf == NULL || cap <= 0) {
    return;
  }
  const char * msg = message != NULL ? message : "";
  int32_t len = (int32_t)strlen(msg);
  if (len > cap - 1) {
    len = cap - 1;
  }
  memcpy(buf, msg, (size_t)len);
  buf[len] = '\0';
}

static int32_t fail(char * err_buf, int32_t err_cap, int32_t code, const char * message) {
  set_error(err_buf, err_cap, message);
  return code;
}

static LONG load_flag(volatile LONG * flag) {
#ifdef _WIN32
  return InterlockedCompareExchange(flag, 0, 0);
#else
  return *flag;
#endif
}

static bool file_exists_utf8(const char * path) {
  if (path == NULL || path[0] == '\0') {
    return false;
  }
#ifdef _WIN32
  const int wlen = MultiByteToWideChar(CP_UTF8, 0, path, -1, NULL, 0);
  if (wlen <= 0) {
    return false;
  }
  wchar_t * wpath = (wchar_t *)malloc(sizeof(wchar_t) * (size_t)wlen);
  if (wpath == NULL) {
    return false;
  }
  MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, wlen);
  const DWORD attr = GetFileAttributesW(wpath);
  free(wpath);
  return attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY) == 0;
#else
  return access(path, F_OK) == 0;
#endif
}

/// 用模型自带 chat template 格式化；模型没有模板时退化为纯文本补全。
static char * build_prompt(llm_engine * engine,
                           const char * system_prompt,
                           const char * user_prompt) {
  const char * sys = (system_prompt != NULL && system_prompt[0] != '\0') ? system_prompt : NULL;
  const char * usr = user_prompt != NULL ? user_prompt : "";

  struct llama_chat_message messages[2];
  size_t n_msg = 0;
  if (sys != NULL) {
    messages[n_msg].role = "system";
    messages[n_msg].content = sys;
    n_msg++;
  }
  messages[n_msg].role = "user";
  messages[n_msg].content = usr;
  n_msg++;

  const char * tmpl = llama_model_chat_template(engine->model, NULL);
  const int32_t need = llama_chat_apply_template(tmpl, messages, n_msg, true, NULL, 0);
  if (need > 0) {
    char * out = (char *)malloc((size_t)need + 1);
    if (out != NULL) {
      const int32_t written =
          llama_chat_apply_template(tmpl, messages, n_msg, true, out, need + 1);
      if (written > 0) {
        out[written] = '\0';
        return out;
      }
      free(out);
    }
  }

  const size_t sys_len = sys != NULL ? strlen(sys) : 0;
  const size_t usr_len = strlen(usr);
  const size_t total = sys_len + usr_len + 4;
  char * plain = (char *)malloc(total);
  if (plain == NULL) {
    return NULL;
  }
  if (sys_len > 0) {
    snprintf(plain, total, "%s\n\n%s\n", sys, usr);
  } else {
    snprintf(plain, total, "%s\n", usr);
  }
  return plain;
}

llm_engine * llm_load(const char * model_path,
                      int32_t n_ctx,
                      int32_t n_threads,
                      int32_t n_batch,
                      char * err_buf,
                      int32_t err_cap) {
  if (model_path == NULL || model_path[0] == '\0') {
    fail(err_buf, err_cap, LLM_ERR_INVALID_ARG, "model_path is empty");
    return NULL;
  }
  if (!file_exists_utf8(model_path)) {
    fail(err_buf, err_cap, LLM_ERR_MODEL_MISSING, "model file not found");
    return NULL;
  }

  if (n_ctx <= 0) {
    n_ctx = 2048;
  }
  if (n_batch <= 0) {
    n_batch = 512;
  }
  if (n_batch > n_ctx) {
    n_batch = n_ctx;
  }
  if (n_threads <= 0) {
    n_threads = 4;
  }

#ifdef _WIN32
  if (InterlockedIncrement(&g_backend_users) == 1) {
    llama_backend_init();
  }
#else
  if (++g_backend_users == 1) {
    llama_backend_init();
  }
#endif

  struct llama_model_params mparams = llama_model_default_params();
  mparams.n_gpu_layers = 0;
  mparams.use_mmap = true;

  struct llama_model * model = llama_model_load_from_file(model_path, mparams);
  if (model == NULL) {
    fail(err_buf, err_cap, LLM_ERR_MODEL_LOAD, "failed to load model (missing or corrupt gguf)");
#ifdef _WIN32
    if (InterlockedDecrement(&g_backend_users) == 0) {
      llama_backend_free();
    }
#else
    if (--g_backend_users == 0) {
      llama_backend_free();
    }
#endif
    return NULL;
  }

  struct llama_context_params cparams = llama_context_default_params();
  cparams.n_ctx = (uint32_t)n_ctx;
  cparams.n_batch = (uint32_t)n_batch;
  cparams.n_threads = n_threads;
  cparams.n_threads_batch = n_threads;

  struct llama_context * ctx = llama_init_from_model(model, cparams);
  if (ctx == NULL) {
    llama_model_free(model);
    fail(err_buf, err_cap, LLM_ERR_CONTEXT, "failed to create llama context");
#ifdef _WIN32
    if (InterlockedDecrement(&g_backend_users) == 0) {
      llama_backend_free();
    }
#else
    if (--g_backend_users == 0) {
      llama_backend_free();
    }
#endif
    return NULL;
  }

  llm_engine * engine = (llm_engine *)calloc(1, sizeof(llm_engine));
  if (engine == NULL) {
    llama_free(ctx);
    llama_model_free(model);
    fail(err_buf, err_cap, LLM_ERR_UNKNOWN, "out of memory (engine)");
    return NULL;
  }
  engine->model = model;
  engine->ctx = ctx;
  engine->vocab = llama_model_get_vocab(model);
  engine->n_ctx = n_ctx;
  engine->n_batch = n_batch;
  engine->busy = 0;
  engine->cancel_requested = 0;
  return engine;
}

void llm_free(llm_engine * engine) {
  if (engine == NULL) {
    return;
  }
  if (engine->ctx != NULL) {
    llama_free(engine->ctx);
  }
  if (engine->model != NULL) {
    llama_model_free(engine->model);
  }
  free(engine);
#ifdef _WIN32
  if (InterlockedDecrement(&g_backend_users) == 0) {
    llama_backend_free();
  }
#else
  if (--g_backend_users == 0) {
    llama_backend_free();
  }
#endif
}

int32_t llm_loaded(const llm_engine * engine) {
  return (engine != NULL && engine->model != NULL && engine->ctx != NULL) ? 1 : 0;
}

void llm_cancel(llm_engine * engine) {
  if (engine == NULL) {
    return;
  }
#ifdef _WIN32
  InterlockedExchange(&engine->cancel_requested, 1);
#else
  engine->cancel_requested = 1;
#endif
}

int32_t llm_chat(llm_engine * engine,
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
                 int32_t err_cap) {
  if (engine == NULL || engine->model == NULL || engine->ctx == NULL) {
    return fail(err_buf, err_cap, LLM_ERR_INVALID_ARG, "engine is not loaded");
  }
  if (user_prompt == NULL || user_prompt[0] == '\0') {
    return fail(err_buf, err_cap, LLM_ERR_INVALID_ARG, "prompt is empty");
  }

#ifdef _WIN32
  if (InterlockedCompareExchange(&engine->busy, 1, 0) != 0) {
    return fail(err_buf, err_cap, LLM_ERR_BUSY, "engine is busy");
  }
  InterlockedExchange(&engine->cancel_requested, 0);
#else
  if (engine->busy != 0) {
    return fail(err_buf, err_cap, LLM_ERR_BUSY, "engine is busy");
  }
  engine->busy = 1;
  engine->cancel_requested = 0;
#endif

  int32_t result = LLM_OK;
  char * prompt = build_prompt(engine, system_prompt, user_prompt);
  llama_token * tokens = NULL;
  struct llama_sampler * sampler = NULL;

  if (prompt == NULL) {
    result = fail(err_buf, err_cap, LLM_ERR_UNKNOWN, "out of memory (prompt)");
    goto cleanup;
  }

  {
    int32_t max_out = max_tokens > 0 ? max_tokens : 128;
    if (max_out >= engine->n_ctx) {
      max_out = engine->n_ctx - 1;
    }
    if (max_out <= 0) {
      result = fail(err_buf, err_cap, LLM_ERR_INVALID_ARG, "n_ctx is too small");
      goto cleanup;
    }

    const int32_t text_len = (int32_t)strlen(prompt);
    int32_t n_tokens = llama_tokenize(engine->vocab, prompt, text_len, NULL, 0, true, true);
    if (n_tokens == INT32_MIN) {
      result = fail(err_buf, err_cap, LLM_ERR_TOKENIZE, "tokenization overflow");
      goto cleanup;
    }
    if (n_tokens < 0) {
      n_tokens = -n_tokens;
    }
    if (n_tokens == 0) {
      result = fail(err_buf, err_cap, LLM_ERR_TOKENIZE, "prompt produced no tokens");
      goto cleanup;
    }

    tokens = (llama_token *)malloc(sizeof(llama_token) * (size_t)n_tokens);
    if (tokens == NULL) {
      result = fail(err_buf, err_cap, LLM_ERR_UNKNOWN, "out of memory (tokens)");
      goto cleanup;
    }
    int32_t n = llama_tokenize(engine->vocab, prompt, text_len, tokens, n_tokens, true, true);
    if (n < 0) {
      result = fail(err_buf, err_cap, LLM_ERR_TOKENIZE, "failed to tokenize prompt");
      goto cleanup;
    }

    // 超长 prompt 截断：保留最近 budget 个 token，保证 prompt + 输出不超过 n_ctx。
    const int32_t budget = engine->n_ctx - max_out;
    if (budget < 1) {
      result = fail(err_buf, err_cap, LLM_ERR_PROMPT_TOO_LONG, "prompt budget is zero");
      goto cleanup;
    }
    if (n > budget) {
      const int32_t drop = n - budget;
      memmove(tokens, tokens + drop, sizeof(llama_token) * (size_t)budget);
      n = budget;
    }

    llama_memory_clear(llama_get_memory(engine->ctx), true);

    // llama.cpp 要求单次 decode 的 token 数不超过 n_batch，超过会断言崩溃，
    // 所以 prompt 必须按 n_batch 分块喂入（位置由 llama 自动递增）。
    for (int32_t offset = 0; offset < n; offset += engine->n_batch) {
      int32_t count = n - offset;
      if (count > engine->n_batch) {
        count = engine->n_batch;
      }
      struct llama_batch prompt_batch = llama_batch_get_one(tokens + offset, count);
      if (llama_decode(engine->ctx, prompt_batch) != 0) {
        result = fail(err_buf, err_cap, LLM_ERR_DECODE, "failed to decode prompt");
        goto cleanup;
      }
    }
    free(tokens);
    tokens = NULL;

    struct llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    sampler = llama_sampler_chain_init(sparams);
    if (sampler == NULL) {
      result = fail(err_buf, err_cap, LLM_ERR_UNKNOWN, "failed to create sampler");
      goto cleanup;
    }
    if (temperature <= 0.0f) {
      llama_sampler_chain_add(sampler, llama_sampler_init_greedy());
    } else {
      const int32_t k = top_k > 0 ? top_k : 40;
      const float p = (top_p > 0.0f && top_p <= 1.0f) ? top_p : 0.95f;
      llama_sampler_chain_add(sampler, llama_sampler_init_top_k(k));
      llama_sampler_chain_add(sampler, llama_sampler_init_top_p(p, 1));
      llama_sampler_chain_add(sampler, llama_sampler_init_temp(temperature));
      llama_sampler_chain_add(sampler, llama_sampler_init_dist(seed));
    }

    for (int32_t i = 0; i < max_out; i++) {
      if (load_flag(&engine->cancel_requested) != 0) {
        result = fail(err_buf, err_cap, LLM_ERR_CANCELLED, "generation cancelled");
        break;
      }

      const llama_token id = llama_sampler_sample(sampler, engine->ctx, -1);
      if (llama_vocab_is_eog(engine->vocab, id)) {
        break;
      }
      llama_sampler_accept(sampler, id);

      char piece[256];
      const int32_t piece_len =
          llama_token_to_piece(engine->vocab, id, piece, (int32_t)sizeof(piece), 0, false);
      if (piece_len > 0 && callback != NULL) {
        callback(piece, piece_len, user_data);
      }

      struct llama_batch token_batch = llama_batch_get_one((llama_token *)&id, 1);
      if (llama_decode(engine->ctx, token_batch) != 0) {
        result = fail(err_buf, err_cap, LLM_ERR_DECODE, "failed to decode generated token");
        break;
      }
    }
  }

cleanup:
  free(tokens);
  if (sampler != NULL) {
    llama_sampler_free(sampler);
  }
  free(prompt);
#ifdef _WIN32
  InterlockedExchange(&engine->busy, 0);
#else
  engine->busy = 0;
#endif
  return result;
}

const char * llm_error_string(int32_t code) {
  switch (code) {
    case LLM_OK:
      return "ok";
    case LLM_ERR_MODEL_MISSING:
      return "model file not found";
    case LLM_ERR_MODEL_LOAD:
      return "failed to load model (missing or corrupt gguf)";
    case LLM_ERR_CONTEXT:
      return "failed to create llama context";
    case LLM_ERR_TOKENIZE:
      return "failed to tokenize prompt";
    case LLM_ERR_DECODE:
      return "failed to decode tokens";
    case LLM_ERR_CANCELLED:
      return "generation cancelled";
    case LLM_ERR_BUSY:
      return "engine is busy";
    case LLM_ERR_INVALID_ARG:
      return "invalid argument";
    case LLM_ERR_PROMPT_TOO_LONG:
      return "prompt too long for context";
    case LLM_ERR_UNKNOWN:
    default:
      return "unknown error";
  }
}
