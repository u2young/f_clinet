# Download the GGUF model listed in models/manifest.json, verify sha256, and
# mirror manifest.json into the destination so the app can validate it.
# ASCII only: Windows PowerShell 5 misparses non-ASCII here.
#
# Usage:
#   .\scripts\fetch_model.ps1
#   .\scripts\fetch_model.ps1 -ModelId tiny-stories
#   .\scripts\fetch_model.ps1 -Dest "$env:TEMP\models" -Force
param(
    [string]$ModelId = 'qwen2.5-0.5b-instruct-q4_k_m',
    [string]$Dest = '',
    [string]$BaseUrl = 'https://modelscope.cn/models/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/master',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$manifestPath = Join-Path $repoRoot 'models\manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath)) {
    throw "manifest not found: $manifestPath"
}
if (-not $Dest) {
    if (-not $env:LOCALAPPDATA) { throw 'LOCALAPPDATA is not set; pass -Dest.' }
    $Dest = Join-Path $env:LOCALAPPDATA 'f_clinet\models'
}

$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$entry = $manifest.models | Where-Object { $_.id -eq $ModelId } | Select-Object -First 1
if (-not $entry) {
    throw "model '$ModelId' not found in $manifestPath"
}

New-Item -ItemType Directory -Force -Path $Dest | Out-Null
Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $Dest 'manifest.json') -Force

$target = Join-Path $Dest $entry.file
$expected = $entry.sha256.ToLower()

if ((Test-Path -LiteralPath $target) -and -not $Force) {
    $actual = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLower()
    if ($actual -eq $expected) {
        Write-Output "model   : $($entry.id) already present, sha256 OK"
        exit 0
    }
    Write-Output "model   : sha256 mismatch, re-downloading"
}

if ($entry.id -eq 'tiny-stories') {
    $tiny = Join-Path $repoRoot 'test_assets\tiny.gguf'
    if (-not (Test-Path -LiteralPath $tiny)) { throw "missing $tiny" }
    Copy-Item -LiteralPath $tiny -Destination $target -Force
} else {
    $url = "$BaseUrl/$($entry.file)"
    $partial = "$target.part"
    if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
    Write-Output "download: $url"
    & curl.exe -L --fail --retry 3 --retry-delay 3 -o $partial $url
    if ($LASTEXITCODE -ne 0) {
        throw "download failed with exit code $LASTEXITCODE"
    }
    $actual = (Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) {
        Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
        throw "sha256 mismatch for $($entry.file)`nexpected: $expected`nactual  : $actual"
    }
    Move-Item -LiteralPath $partial -Destination $target -Force
}

$final = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLower()
if ($final -ne $expected) {
    throw "post-copy sha256 mismatch for $target"
}
$sizeMb = [math]::Round((Get-Item -LiteralPath $target).Length / 1MB, 1)
Write-Output "model   : $($entry.id) ready ($sizeMb MB) in $Dest"
