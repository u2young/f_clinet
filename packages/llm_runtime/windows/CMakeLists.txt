# 应用侧（Flutter 插件）只链接预编译产物：
# - llama.lib / ggml*.lib / 头文件来自 packages/llm_runtime/third_party/llm_engine/windows/x64
# - 不参与 llama.cpp 源码编译，因此删除 native/ 后本工程仍能构建
cmake_minimum_required(VERSION 3.14)
project(llm_runtime LANGUAGES C)

set(ENGINE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/llm_engine/windows/x64")

if(NOT EXISTS "${ENGINE_DIR}/lib/llama.lib")
  message(FATAL_ERROR
    "缺少预编译推理引擎。请先执行：powershell -ExecutionPolicy Bypass -File native/llama/build.ps1")
endif()

add_library(llm_runtime SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/../src/llm_shim.c"
)

target_include_directories(llm_runtime PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../src"
  "${ENGINE_DIR}/include"
)
target_link_directories(llm_runtime PRIVATE "${ENGINE_DIR}/lib")
target_link_libraries(llm_runtime PRIVATE
  llama
  ggml
  ggml-base
  ggml-cpu
)
target_compile_definitions(llm_runtime PRIVATE LLM_SHIM_BUILD_DLL)
set_property(TARGET llm_runtime PROPERTY C_STANDARD 11)
set_property(TARGET llm_runtime PROPERTY C_STANDARD_REQUIRED ON)

if(MSVC)
  target_compile_options(llm_runtime PRIVATE /utf-8)
endif()

set_target_properties(llm_runtime PROPERTIES
  OUTPUT_NAME "llm_runtime"
  PREFIX ""
  # 预编译 llama.lib 固定用 /MD 构建；让插件在 Debug/Release 都链接同一 CRT，
  # 避免 Debug 下出现 LNK4098（MSVCRT 冲突）。
  MSVC_RUNTIME_LIBRARY "MultiThreadedDLL"
)

# Flutter 工具链据此把 DLL 打包到应用产物旁（变量名必须是小写 bundled_libraries）。
set(llm_runtime_bundled_libraries $<TARGET_FILE:llm_runtime> PARENT_SCOPE)
