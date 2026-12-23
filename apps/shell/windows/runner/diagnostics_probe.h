#ifndef RUNNER_DIAGNOSTICS_PROBE_H_
#define RUNNER_DIAGNOSTICS_PROBE_H_

#include <windows.h>

#include <map>
#include <string>

// Windows-side implementation of the diagnostics probe.
//
// Conventions (keep in sync with the Dart side):
// * durations use QPC (monotonic clock), in milliseconds;
// * CPU is "percent of one core" (100 = one core saturated);
// * memory is reported in MB, both WorkingSet and PrivateBytes.
//
// ASCII only: MSVC compiles the runner without /utf-8, and /WX turns the
// resulting C4819 warning into an error.
namespace diagnostics {

// Call once at process entry; every duration is relative to this instant.
void CaptureProcessStart();

// Monotonic milliseconds since process entry.
double UptimeMs();

// Reads CPU / memory. The first call returns the average since process start.
bool ReadProcessUsage(double* cpu_percent, double* working_set_mb,
                      double* private_mb);

// Device environment: OS version / build, CPU model and cores, RAM, screen.
std::map<std::string, std::string> ReadEnvironment();

}  // namespace diagnostics

#endif  // RUNNER_DIAGNOSTICS_PROBE_H_
