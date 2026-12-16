param(
    [switch]$Clean,
    [switch]$NoPackage,
    [string]$Sbcl = "",
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

if ($Help) {
    Write-Host @"
Usage: scripts/build.ps1 [options]

Configure, compile, build a native executable for the host OS/architecture,
and package it with settings/example skill assets.

Options:
  -Clean         Remove dist/ and build/ before building
  -NoPackage     Build the executable only; skip release directory/zip
  -Sbcl PATH     SBCL executable to use
  -Help          Show this help
"@
    exit 0
}

$Root = Split-Path -Parent $PSScriptRoot
if ($Clean) {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue (Join-Path $Root "dist")
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue (Join-Path $Root "build")
}

& (Join-Path $PSScriptRoot "config.ps1") -Sbcl $Sbcl
$cfg = Read-PlatformEnv -Path (Join-Path $Root "build/platform.env")
$sbclPath = $cfg["COMMON_HARNESS_SBCL"]

& (Join-Path $PSScriptRoot "compile.ps1") -Sbcl $sbclPath

$dist = Join-Path $Root "dist"
New-Item -ItemType Directory -Force -Path $dist | Out-Null
$os = $cfg["COMMON_HARNESS_OS"]
$binName = if ($os -eq "windows") { "cm.exe" } else { "cm" }
Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $dist "cm")
Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $dist "cm.exe")
Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $dist "common-harness")
Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $dist "common-harness.exe")

& $sbclPath --script (Join-Path $Root "build.lisp") --output $dist
if ($LASTEXITCODE -ne 0) {
    throw "build.lisp failed with exit code $LASTEXITCODE"
}
$binary = Join-Path $dist $binName
if (-not (Test-Path $binary)) {
    throw "expected binary was not built: $binary"
}
$versionOutput = (& $binary --version)
Write-Host "Executable: $binary ($versionOutput)"

if (-not $NoPackage) {
    $pkgName = "common-harness-$($cfg['COMMON_HARNESS_VERSION'])-$($cfg['COMMON_HARNESS_PLATFORM'])"
    $releaseDir = Join-Path $dist "release"
    $pkgDir = Join-Path $releaseDir $pkgName
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $pkgDir
    New-Item -ItemType Directory -Force -Path (Join-Path $pkgDir "skills/code-review") | Out-Null
    Copy-Item -Force $binary (Join-Path $pkgDir $binName)
    Copy-Item -Force (Join-Path $Root "settings.example.json") (Join-Path $pkgDir "settings.example.json")
    Copy-Item -Force (Join-Path $Root "README.md") (Join-Path $pkgDir "README.md")
    Copy-Item -Force (Join-Path $Root "skills/code-review/SKILL.md") (Join-Path $pkgDir "skills/code-review/SKILL.md")
    Copy-Item -Force (Join-Path $PSScriptRoot "install.ps1") (Join-Path $pkgDir "install.ps1")
    $archive = Join-Path $releaseDir "$pkgName.zip"
    Remove-Item -Force -ErrorAction SilentlyContinue $archive
    Compress-Archive -Path $pkgDir -DestinationPath $archive -Force
    Write-Host "Package dir: $pkgDir"
    Write-Host "Archive:     $archive"
}
