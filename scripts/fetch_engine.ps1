# Download the prebuilt llama.cpp engine from a GitHub release and unpack it.
# ASCII only: Windows PowerShell 5 misparses non-ASCII here.
#
# Usage:
#   .\scripts\fetch_engine.ps1                         # latest engine-b6000 release
#   .\scripts\fetch_engine.ps1 -Tag engine-b6000
#   .\scripts\fetch_engine.ps1 -ZipPath .\engine.zip   # offline, skip download
#
# Output goes to packages\llm_runtime\third_party\llm_engine (gitignored), which
# is exactly the layout the Windows plugin expects.
param(
    [string]$Tag = 'engine-b6000',
    [string]$Repo = '',
    [string]$Dest = '',
    [string]$ZipPath = '',
    [string]$Token = $env:GITHUB_TOKEN,
    [switch]$KeepTemp
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $Dest) {
    $Dest = Join-Path $repoRoot 'packages\llm_runtime\third_party\llm_engine'
}

function Resolve-RepoSlug {
    if ($env:GITHUB_REPOSITORY) { return $env:GITHUB_REPOSITORY }
    $url = (& git -C $repoRoot remote get-url origin) 2>$null
    if ($url -match 'github\.com[:/](?<slug>[^/]+/[^/.]+)') {
        return $Matches['slug']
    }
    throw 'Cannot resolve GitHub repo. Pass -Repo owner/name.'
}

function Get-ReleaseAssetUrl {
    param([string]$Slug, [string]$ReleaseTag, [string]$Pattern)
    $api = "https://api.github.com/repos/$Slug/releases/tags/$ReleaseTag"
    $headers = @{ 'User-Agent' = 'f_clinet-ci' }
    if ($Token) { $headers['Authorization'] = "Bearer $Token" }
    $release = Invoke-RestMethod -Uri $api -Headers $headers
    $asset = $release.assets | Where-Object { $_.name -like $Pattern } | Select-Object -First 1
    if (-not $asset) {
        throw "asset '$Pattern' not found in release $ReleaseTag of $Slug"
    }
    return $asset.browser_download_url
}

function Download-File {
    param([string]$Url, [string]$Target)
    $headers = @{ 'User-Agent' = 'f_clinet-ci' }
    if ($Token) { $headers['Authorization'] = "Bearer $Token" }
    Invoke-WebRequest -Uri $Url -OutFile $Target -UseBasicParsing -Headers $headers
}

function Assert-Sha256 {
    param([string]$File, [string]$Expected)
    $actual = (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $Expected.ToLower()) {
        throw "sha256 mismatch for $File`nexpected: $Expected`nactual  : $actual"
    }
    return $actual
}

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("f_clinet_engine_" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tempDir | Out-Null

try {
    $zip = $ZipPath
    if (-not $zip) {
        $slug = Resolve-RepoSlug
        Write-Output "fetch   : $slug release $Tag"
        $zipName = 'llm-engine-win-x64-b6000.zip'
        $zip = Join-Path $tempDir $zipName
        Download-File -Url (Get-ReleaseAssetUrl -Slug $slug -ReleaseTag $Tag -Pattern '*.zip') -Target $zip
        $shaFile = Join-Path $tempDir "$zipName.sha256"
        Download-File -Url (Get-ReleaseAssetUrl -Slug $slug -ReleaseTag $Tag -Pattern '*.sha256') -Target $shaFile
        $expected = (Get-Content -LiteralPath $shaFile -TotalCount 1).Trim().Split(' ')[0]
        $hash = Assert-Sha256 -File $zip -Expected $expected
        Write-Output "sha256  : $hash"
    } else {
        if (-not (Test-Path -LiteralPath $zip)) {
            throw "zip not found: $zip"
        }
        $sidecar = "$zip.sha256"
        if (Test-Path -LiteralPath $sidecar) {
            $expected = (Get-Content -LiteralPath $sidecar -TotalCount 1).Trim().Split(' ')[0]
            $hash = Assert-Sha256 -File $zip -Expected $expected
            Write-Output "sha256  : $hash"
        }
        Write-Output "source  : local zip $zip"
    }

    if (Test-Path -LiteralPath $Dest) {
        Remove-Item -LiteralPath $Dest -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    Expand-Archive -LiteralPath $zip -DestinationPath $Dest -Force

    $dll = Join-Path $Dest 'windows\x64\llm_runtime.dll'
    if (-not (Test-Path -LiteralPath $dll)) {
        throw "unexpected archive layout, missing: $dll"
    }
    Write-Output "engine  : $Dest"
    Write-Output "downloaded engine from release $Tag"
}
finally {
    if (-not $KeepTemp -and (Test-Path -LiteralPath $tempDir)) {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
