# Build the Windows installer and print a size report.
# ASCII only: Windows PowerShell 5 misparses non-ASCII here.
#
# Usage:
#   .\scripts\package.ps1                       # release build + Qwen model
#   .\scripts\package.ps1 -SkipBuild            # reuse apps\shell\build output
#   .\scripts\package.ps1 -SkipModels           # lite package, no model (dev only)
#   .\scripts\package.ps1 -ModelId tiny-stories # choose another manifest entry
#
# Output:
#   artifacts\f_clinet-<version>-setup.exe
#   artifacts\size-report.md
param(
    [string]$ModelId = 'qwen2.5-0.5b-instruct-q4_k_m',
    [string]$ModelsSource = '',
    [string]$Flutter = '',
    [string]$Iscc = '',
    [int]$MaxSizeMb = 600,
    [switch]$SkipBuild,
    [switch]$SkipModels
)

$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
$appDir = Join-Path $repo 'apps\shell'
$release = Join-Path $appDir 'build\windows\x64\runner\Release'
$artifacts = Join-Path $repo 'artifacts'
$iss = Join-Path $repo 'installer\f_clinet.iss'

if (-not $ModelsSource) {
    $ModelsSource = Join-Path $env:LOCALAPPDATA 'f_clinet\models'
}

function Find-Flutter {
    if ($Flutter) { return $Flutter }
    $cmd = Get-Command flutter.bat -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    if ($env:FLUTTER_ROOT) {
        $candidate = Join-Path $env:FLUTTER_ROOT 'bin\flutter.bat'
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    throw 'flutter.bat not found. Pass -Flutter <path to flutter.bat>.'
}

function Find-Iscc {
    if ($Iscc) { return $Iscc }
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($env:LOCALAPPDATA) {
        $candidates.Add((Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'))
    }
    if (${env:ProgramFiles(x86)}) {
        $candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'))
    }
    if ($env:ProgramFiles) {
        $candidates.Add((Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'))
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    throw 'ISCC.exe not found. Install Inno Setup 6 or pass -Iscc <path to ISCC.exe>.'
}

function Get-Manifest {
    param([string]$Dir)
    $path = Join-Path $Dir 'manifest.json'
    if (-not (Test-Path -LiteralPath $path)) {
        throw "manifest.json not found in $Dir"
    }
    return Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
}

function Copy-OrHardlink {
    param([string]$Source, [string]$Target)
    try {
        New-Item -ItemType HardLink -Path $Target -Value $Source -ErrorAction Stop | Out-Null
    }
    catch {
        Copy-Item -LiteralPath $Source -Destination $Target -Force
    }
}

function Get-DirSize {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -File -Force | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $sum) { return 0 }
    return [int64]$sum
}

# App-local VC++ runtime: a clean machine without the redistributable cannot
# load f_clinet.exe / llm_runtime.dll, so ship the three DLLs next to the exe.
function Find-VcRuntimeDir {
    $roots = New-Object System.Collections.Generic.List[string]
    if ($env:VCToolsRedistDir) {
        $roots.Add((Join-Path $env:VCToolsRedistDir 'x64'))
    }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $vswhere) {
        $installPath = & $vswhere -latest -products * -property installationPath
        if ($installPath) {
            $redist = Join-Path $installPath 'VC\Redist\MSVC'
            if (Test-Path -LiteralPath $redist) { $roots.Add($redist) }
        }
    }
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $dirs = Get-ChildItem -LiteralPath $root -Recurse -Directory -Filter 'Microsoft.VC*.CRT' -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -like '*\x64\*' }
        $latest = $dirs | Where-Object {
            Test-Path -LiteralPath (Join-Path $_.FullName 'vcruntime140.dll')
        } | Sort-Object FullName -Descending | Select-Object -First 1
        if ($latest) { return $latest.FullName }
    }
    return ''
}

function Format-Mb {
    param([int64]$Bytes)
    return ('{0:N1} MB' -f ($Bytes / 1MB))
}

# 1. Version from the app shell (single source of truth).
$versionLine = Select-String -LiteralPath (Join-Path $appDir 'pubspec.yaml') -Pattern '^version:\s*(.+)$' | Select-Object -First 1
if (-not $versionLine) { throw 'Cannot read version from apps\shell\pubspec.yaml' }
$version = $versionLine.Matches[0].Groups[1].Value.Trim()

Write-Output "== f_clinet packaging =="
Write-Output "version : $version"
Write-Output "repo    : $repo"

# 2. Build the Windows release bundle.
if (-not $SkipBuild) {
    $flutterExe = Find-Flutter
    Write-Output "build   : $flutterExe build windows --release"
    Push-Location $appDir
    try {
        & $flutterExe build windows --release "--dart-define=APP_VERSION=$version"
        if ($LASTEXITCODE -ne 0) { throw "flutter build failed with exit code $LASTEXITCODE" }
    }
    finally {
        Pop-Location
    }
}
if (-not (Test-Path -LiteralPath (Join-Path $release 'f_clinet.exe'))) {
    throw "release bundle not found: $release (run without -SkipBuild)"
}

# 3. Stage the model: copy the chosen GGUF and make it the manifest default,
#    otherwise the installed app would look for the dev-only tiny model.
$stagedModels = Join-Path $artifacts 'stage\models'
if (-not $SkipModels) {
    $manifest = Get-Manifest -Dir $ModelsSource
    $entry = $manifest.models | Where-Object { $_.id -eq $ModelId } | Select-Object -First 1
    if (-not $entry) { throw "model '$ModelId' not found in $ModelsSource\manifest.json" }
    $modelFile = Join-Path $ModelsSource $entry.file
    if (-not (Test-Path -LiteralPath $modelFile)) { throw "model file missing: $modelFile" }

    if (Test-Path -LiteralPath $stagedModels) {
        Remove-Item -LiteralPath $stagedModels -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $stagedModels | Out-Null
    Copy-Item -LiteralPath (Join-Path $ModelsSource 'manifest.json') -Destination (Join-Path $stagedModels 'manifest.json') -Force
    Copy-OrHardlink -Source $modelFile -Target (Join-Path $stagedModels $entry.file)

    $packaged = [ordered]@{
        schemaVersion = 1
        default       = $entry.id
        models        = @($entry)
    }
    $packaged | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $stagedModels 'manifest.json') -Encoding ASCII
    Write-Output "model   : $($entry.id) ($(Format-Mb (Get-Item -LiteralPath $modelFile).Length))"
}
else {
    Write-Output 'model   : skipped (lite package)'
}

# 3.5 Stage app-local VC++ runtime DLLs.
$stagedCrt = Join-Path $artifacts 'stage\crt'
$vcDir = Find-VcRuntimeDir
if ($vcDir) {
    if (Test-Path -LiteralPath $stagedCrt) {
        Remove-Item -LiteralPath $stagedCrt -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $stagedCrt | Out-Null
    foreach ($name in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
        $source = Join-Path $vcDir $name
        if (Test-Path -LiteralPath $source) {
            Copy-Item -LiteralPath $source -Destination (Join-Path $stagedCrt $name) -Force
        }
    }
    Write-Output "crt     : $vcDir"
}
else {
    Write-Warning 'VC++ runtime not found; installer will skip app-local CRT DLLs.'
}

# 4. Compile the installer.
$isccExe = Find-Iscc
New-Item -ItemType Directory -Force -Path $artifacts | Out-Null
$includeModels = '1'
if ($SkipModels) { $includeModels = '0' }
$issArgs = @(
    "/DSourceDir=$release",
    "/DModelsDir=$stagedModels",
    "/DMyAppVersion=$version",
    "/DIncludeModels=$includeModels",
    "/O$artifacts",
    $iss
)
if ($vcDir) {
    $issArgs = @("/DCrtDir=$stagedCrt") + $issArgs
}
Write-Output "compile : $isccExe"
& $isccExe $issArgs
if ($LASTEXITCODE -ne 0) { throw "ISCC failed with exit code $LASTEXITCODE" }

$setup = Join-Path $artifacts "f_clinet-$version-setup.exe"
if (-not (Test-Path -LiteralPath $setup)) { throw "installer not produced: $setup" }

# 5. Size report: installed footprint by category + installer size + gate.
$exeBytes = (Get-ChildItem -LiteralPath $release -File -Filter *.exe | Measure-Object -Property Length -Sum).Sum
$dllBytes = (Get-ChildItem -LiteralPath $release -File -Filter *.dll | Measure-Object -Property Length -Sum).Sum
$dataBytes = Get-DirSize -Path (Join-Path $release 'data')
$modelsBytes = Get-DirSize -Path $stagedModels
$crtBytes = Get-DirSize -Path $stagedCrt
$installedBytes = Get-DirSize -Path $release
if (-not $SkipModels) { $installedBytes += $modelsBytes }
$installedBytes += $crtBytes
$installerBytes = (Get-Item -LiteralPath $setup).Length
$limitBytes = [int64]$MaxSizeMb * 1MB

$lines = @(
    '# f_clinet Windows size report',
    '',
    "Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
    "Version: $version",
    "Model: $(if ($SkipModels) { '(none)' } else { $ModelId })",
    '',
    '| Item | Size |',
    '|---|---|',
    "| f_clinet.exe | $(Format-Mb ([int64]$exeBytes)) |",
    "| DLL (Flutter + plugins) | $(Format-Mb ([int64]$dllBytes)) |",
    "| data (assets / icudtl) | $(Format-Mb ([int64]$dataBytes)) |",
    "| VC++ runtime (app-local) | $(Format-Mb ([int64]$crtBytes)) |",
    "| models | $(Format-Mb ([int64]$modelsBytes)) |",
    "| installed footprint | $(Format-Mb ([int64]$installedBytes)) |",
    "| installer (setup.exe) | $(Format-Mb ([int64]$installerBytes)) |",
    '',
    "Budget: $MaxSizeMb MB -> $(if ($installerBytes -le $limitBytes) { 'PASS' } else { 'FAIL' })"
)
$report = Join-Path $artifacts 'size-report.md'
$lines | Set-Content -LiteralPath $report -Encoding ASCII

Write-Output ''
$lines | ForEach-Object { Write-Output $_ }
Write-Output ''
Write-Output "installer: $setup"
Write-Output "report   : $report"

if ($installerBytes -gt $limitBytes) {
    Write-Error "installer exceeds budget: $(Format-Mb ([int64]$installerBytes)) > $MaxSizeMb MB"
    exit 1
}
