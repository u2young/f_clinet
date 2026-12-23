#include "diagnostics_probe.h"

#include <psapi.h>
#include <winternl.h>

#include <string>
#include <vector>

// ASCII only: MSVC compiles the runner without /utf-8 and /WX promotes the
// C4819 codepage warning to an error.
namespace diagnostics {

namespace {

LARGE_INTEGER g_start_qpc = {};
LARGE_INTEGER g_freq = {};
bool g_started = false;

ULARGE_INTEGER g_last_kernel = {};
ULARGE_INTEGER g_last_user = {};
LARGE_INTEGER g_last_usage_qpc = {};

std::string ToUtf8(const wchar_t* value) {
  if (value == nullptr) {
    return std::string();
  }
  const int size = ::WideCharToMultiByte(CP_UTF8, 0, value, -1, nullptr, 0,
                                         nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::vector<char> buffer(static_cast<size_t>(size), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, value, -1, buffer.data(), size, nullptr,
                        nullptr);
  return std::string(buffer.data());
}

bool ReadCpuTimes(ULARGE_INTEGER* kernel, ULARGE_INTEGER* user) {
  FILETIME creation = {}, exit = {}, kernel_time = {}, user_time = {};
  if (!::GetProcessTimes(::GetCurrentProcess(), &creation, &exit, &kernel_time,
                         &user_time)) {
    return false;
  }
  kernel->LowPart = kernel_time.dwLowDateTime;
  kernel->HighPart = kernel_time.dwHighDateTime;
  user->LowPart = user_time.dwLowDateTime;
  user->HighPart = user_time.dwHighDateTime;
  return true;
}

void EnsureStarted() {
  if (!g_started) {
    CaptureProcessStart();
  }
}

}  // namespace

void CaptureProcessStart() {
  ::QueryPerformanceFrequency(&g_freq);
  ::QueryPerformanceCounter(&g_start_qpc);
  ReadCpuTimes(&g_last_kernel, &g_last_user);
  g_last_usage_qpc = g_start_qpc;
  g_started = true;
}

double UptimeMs() {
  EnsureStarted();
  LARGE_INTEGER now = {};
  ::QueryPerformanceCounter(&now);
  const double elapsed =
      static_cast<double>(now.QuadPart - g_start_qpc.QuadPart);
  return elapsed * 1000.0 / static_cast<double>(g_freq.QuadPart);
}

bool ReadProcessUsage(double* cpu_percent, double* working_set_mb,
                      double* private_mb) {
  EnsureStarted();
  ULARGE_INTEGER kernel = {}, user = {};
  if (!ReadCpuTimes(&kernel, &user)) {
    return false;
  }
  LARGE_INTEGER now = {};
  ::QueryPerformanceCounter(&now);
  const double wall_ms =
      static_cast<double>(now.QuadPart - g_last_usage_qpc.QuadPart) * 1000.0 /
      static_cast<double>(g_freq.QuadPart);
  const double kernel_ms =
      static_cast<double>(kernel.QuadPart - g_last_kernel.QuadPart) / 10000.0;
  const double user_ms =
      static_cast<double>(user.QuadPart - g_last_user.QuadPart) / 10000.0;
  *cpu_percent =
      wall_ms > 0.0 ? (kernel_ms + user_ms) / wall_ms * 100.0 : 0.0;
  g_last_kernel = kernel;
  g_last_user = user;
  g_last_usage_qpc = now;

  PROCESS_MEMORY_COUNTERS_EX counters = {};
  counters.cb = sizeof(counters);
  if (::GetProcessMemoryInfo(
          ::GetCurrentProcess(),
          reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&counters),
          sizeof(counters))) {
    *working_set_mb =
        static_cast<double>(counters.WorkingSetSize) / (1024.0 * 1024.0);
    *private_mb =
        static_cast<double>(counters.PrivateUsage) / (1024.0 * 1024.0);
  } else {
    *working_set_mb = 0.0;
    *private_mb = 0.0;
  }
  return true;
}

std::map<std::string, std::string> ReadEnvironment() {
  std::map<std::string, std::string> env;

  // GetVersionEx lies under the compatibility layer; use RtlGetVersion.
  using RtlGetVersionFn = LONG(WINAPI*)(PRTL_OSVERSIONINFOW);
  RTL_OSVERSIONINFOW version = {};
  version.dwOSVersionInfoSize = sizeof(version);
  HMODULE ntdll = ::GetModuleHandleW(L"ntdll.dll");
  if (ntdll != nullptr) {
    auto rtl_get_version = reinterpret_cast<RtlGetVersionFn>(
        ::GetProcAddress(ntdll, "RtlGetVersion"));
    if (rtl_get_version != nullptr) {
      rtl_get_version(&version);
    }
  }
  env["os"] = "Windows " + std::to_string(version.dwMajorVersion) + "." +
              std::to_string(version.dwMinorVersion);
  env["os_build"] = std::to_string(version.dwBuildNumber);

  wchar_t cpu_name[256] = {};
  DWORD cpu_name_size = sizeof(cpu_name);
  HKEY key = nullptr;
  if (::RegOpenKeyExW(HKEY_LOCAL_MACHINE,
                      L"HARDWARE\\DESCRIPTION\\System\\CentralProcessor\\0", 0,
                      KEY_READ, &key) == ERROR_SUCCESS) {
    ::RegQueryValueExW(key, L"ProcessorNameString", nullptr, nullptr,
                       reinterpret_cast<LPBYTE>(cpu_name), &cpu_name_size);
    ::RegCloseKey(key);
  }
  env["cpu"] = ToUtf8(cpu_name);
  SYSTEM_INFO system_info = {};
  ::GetNativeSystemInfo(&system_info);
  env["cores"] = std::to_string(system_info.dwNumberOfProcessors);

  MEMORYSTATUSEX memory = {};
  memory.dwLength = sizeof(memory);
  if (::GlobalMemoryStatusEx(&memory)) {
    env["ram_mb"] =
        std::to_string(memory.ullTotalPhys / (1024ull * 1024ull));
  }

  env["screen"] = std::to_string(::GetSystemMetrics(SM_CXSCREEN)) + "x" +
                  std::to_string(::GetSystemMetrics(SM_CYSCREEN));
  HDC screen_dc = ::GetDC(nullptr);
  if (screen_dc != nullptr) {
    env["screen_dpi"] =
        std::to_string(::GetDeviceCaps(screen_dc, LOGPIXELSX));
    ::ReleaseDC(nullptr, screen_dc);
  }

  return env;
}

}  // namespace diagnostics
