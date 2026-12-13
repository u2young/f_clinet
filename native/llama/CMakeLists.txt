# native/llama：只在本地/CI 预编译推理引擎，应用侧（packages/llm_runtime）
# 只链接这里的产物，不参与 llama.cpp 源码编译。
#
# 固定版本：b6000（commit 3014762ad7316dcdec20016ab5985fb46a27902204d）
cmake_minimum_required(VERSION 3.20)
project(f_clinet_llama LANGUAGES C CXX)

set(LLAMA_CPP_TAG "b6000")

include(FetchContent)
FetchContent_Declare(
  llama
  # 固定 tag；对应 commit 3014762ad7316dcdec20016ab5985fb46a27902204d。
  # 用源码 tarball 而不是 git clone：国内网络下 codeload 明显更快，内容等价。
  URL https://github.com/ggml-org/llama.cpp/archive/refs/tags/b6000.tar.gz
)

# 只编译库：关掉示例/测试/服务端/curl，避免拉无关依赖。
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_CURL OFF CACHE BOOL "" FORCE)
set(GGML_CUDA OFF CACHE BOOL "" FORCE)
set(GGML_VULKAN OFF CACHE BOOL "" FORCE)

FetchContent_MakeAvailable(llama)

set(SHIM_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../packages/llm_runtime/src")
set(STAGE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../packages/llm_runtime/third_party/llm_engine/windows/x64")

# 本地调试/单测用的 DLL：编译 C ABI 垫片，静态链接 llama.cpp 产物。
add_library(llm_runtime SHARED "${SHIM_DIR}/llm_shim.c")
target_include_directories(llm_runtime PRIVATE
  "${SHIM_DIR}"
  "${llama_SOURCE_DIR}/include"
  "${llama_SOURCE_DIR}/ggml/include"
)
target_link_libraries(llm_runtime PRIVATE llama ggml ggml-base ggml-cpu)
target_compile_definitions(llm_runtime PRIVATE LLM_SHIM_BUILD_DLL)
set_property(TARGET llm_runtime PROPERTY C_STANDARD 11)
set_property(TARGET llm_runtime PROPERTY C_STANDARD_REQUIRED ON)
if(MSVC)
  target_compile_options(llm_runtime PRIVATE /utf-8)
endif()
set_target_properties(llm_runtime PROPERTIES
  OUTPUT_NAME "llm_runtime"
  PREFIX ""
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin"
  RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_BINARY_DIR}/bin"
  RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CMAKE_BINARY_DIR}/bin"
)

file(GLOB GGML_HEADERS "${llama_SOURCE_DIR}/ggml/include/*.h")

add_custom_target(stage_engine ALL
  COMMAND ${CMAKE_COMMAND} -E make_directory "${STAGE_DIR}/lib" "${STAGE_DIR}/include"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different $<TARGET_FILE:llama> "${STAGE_DIR}/lib/llama.lib"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different $<TARGET_FILE:ggml> "${STAGE_DIR}/lib/ggml.lib"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different $<TARGET_FILE:ggml-base> "${STAGE_DIR}/lib/ggml-base.lib"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different $<TARGET_FILE:ggml-cpu> "${STAGE_DIR}/lib/ggml-cpu.lib"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different "${llama_SOURCE_DIR}/include/llama.h" "${STAGE_DIR}/include/llama.h"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different ${GGML_HEADERS} "${STAGE_DIR}/include/"
  COMMAND ${CMAKE_COMMAND} -E copy_if_different $<TARGET_FILE:llm_runtime> "${STAGE_DIR}/llm_runtime.dll"
  DEPENDS llama ggml ggml-base ggml-cpu llm_runtime
  COMMENT "stage llama.lib / ggml*.lib / headers / llm_runtime.dll"
)
