# 本机预编译 llama.cpp（固定 tag b6000），产物落到
# packages/llm_runtime/third_party/llm_engine/windows/x64/（gitignore）。
# 用法：powershell -ExecutionPolicy Bypass -File native\llama\build.ps1
param(
  [ValidateSet('Debug', 'Release')]
  [string]$Configuration = 'Release',
  [switch]$Clean
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$build = Join-Path $here 'build'

$cmake = $null
$cmd = Get-Command cmake -ErrorAction SilentlyContinue
if ($cmd) {
  $cmake = $cmd.Source
} else {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (Test-Path $vswhere) {
    $vsPath = & $vswhere -latest -products * -property installationPath
    if ($vsPath) {
      $candidate = Join-Path $vsPath 'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe'
      if (Test-Path $candidate) { $cmake = $candidate }
    }
  }
}
if (-not $cmake) {
  Write-Error 'CMake not found. Install CMake or Visual Studio C++ tools.'
  exit 1
}

if ($Clean -and (Test-Path $build)) {
  Remove-Item -Recurse -Force $build
}

# CI runs windows-latest (VS 2022); the local box uses VS 2019.
$generator = 'Visual Studio 16 2019'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (Test-Path $vswhere) {
  $vsVersion = @(& $vswhere -latest -products * -property installationVersion)[0]
  Write-Output "vswhere latest: $vsVersion"
  if ($vsVersion -and $vsVersion.StartsWith('17.')) {
    $generator = 'Visual Studio 17 2022'
  }
}
Write-Output "cmake: $cmake"
Write-Output "generator: $generator"
& $cmake --version | Select-Object -First 1

& $cmake -S $here -B $build -G $generator -A x64
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

& $cmake --build $build --config $Configuration --target stage_engine
exit $LASTEXITCODE
