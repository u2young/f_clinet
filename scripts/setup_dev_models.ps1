# Copy the dev model set into the application data directory.
# ASCII only: Windows PowerShell 5 misparses non-ASCII here.
$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
$modelsDir = Join-Path $env:LOCALAPPDATA 'f_clinet\models'
New-Item -ItemType Directory -Force -Path $modelsDir | Out-Null

Copy-Item -LiteralPath (Join-Path $repo 'models\manifest.json') -Destination (Join-Path $modelsDir 'manifest.json') -Force
Copy-Item -LiteralPath (Join-Path $repo 'test_assets\tiny.gguf') -Destination (Join-Path $modelsDir 'tiny-stories.gguf') -Force

$manifest = Get-Content -LiteralPath (Join-Path $modelsDir 'manifest.json') -Raw | ConvertFrom-Json
foreach ($model in $manifest.models) {
    $path = Join-Path $modelsDir $model.file
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Output "MISSING $($model.id): $path"
        continue
    }
    $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower()
    if ($actual -eq $model.sha256) {
        Write-Output "OK      $($model.id): $actual"
    }
    else {
        Write-Output "MISMATCH $($model.id): expected $($model.sha256) actual $actual"
    }
}

Write-Output "models dir: $modelsDir"
