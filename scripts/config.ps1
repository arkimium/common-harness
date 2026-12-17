param(
    [string]$Prefix = "",
    [string]$ConfigDir = "",
    [string]$Sbcl = "",
    [string]$OS = "",
    [string]$Arch = "",
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

if ($Help) {
    Write-Host @"
Usage: scripts/config.ps1 [options]

Detect the host OS/CPU architecture, verify build/runtime dependencies, and
write build/platform.env for the compile/build/install scripts.

Options:
  -Prefix DIR       Install prefix recorded for scripts (default: LOCALAPPDATA\Programs\common-harness)
  -ConfigDir DIR    Config directory recorded for install (default: APPDATA\common-harness)
  -Sbcl PATH        SBCL executable (default: COMMON_HARNESS_SBCL, SBCL, or sbcl)
  -OS NAME          OS label to record (default: COMMON_HARNESS_OS or host)
  -Arch NAME        CPU architecture to record (default: COMMON_HARNESS_ARCH or host)
  -Help             Show this help
"@
    exit 0
}

$Root = Split-Path -Parent $PSScriptRoot
if (-not $Prefix) {
    if ($env:COMMON_HARNESS_PREFIX) { $Prefix = $env:COMMON_HARNESS_PREFIX }
    elseif ($env:PREFIX) { $Prefix = $env:PREFIX }
    elseif ($env:LOCALAPPDATA) { $Prefix = Join-Path $env:LOCALAPPDATA "Programs\common-harness" }
    else { $Prefix = Join-Path $HOME ".local" }
}
if (-not $ConfigDir) {
    if ($env:COMMON_HARNESS_CONFIG_DIR) { $ConfigDir = $env:COMMON_HARNESS_CONFIG_DIR }
    elseif ($env:APPDATA) { $ConfigDir = Join-Path $env:APPDATA "common-harness" }
    else { $ConfigDir = Join-Path $HOME ".config/common-harness" }
}

$sbclPath = Resolve-SbclPath -Requested $Sbcl
$sbclVersion = (& $sbclPath --version 2>&1 | Select-Object -First 1)
$sbclArch = Get-SbclRuntimeArch -SbclPath $sbclPath
$curlPath = Resolve-CurlPath
$rgCmd = Get-Command rg -ErrorAction SilentlyContinue
$osOption = $OS
if (-not $osOption) { $osOption = $env:COMMON_HARNESS_OS }
$archOption = $Arch
if (-not $archOption) { $archOption = $env:COMMON_HARNESS_ARCH }
$targetOs = if ($osOption) { Normalize-OS $osOption } else { Get-HostOS }
$targetArch = if ($archOption) { Normalize-Arch $archOption } else { Get-HostArch }
if (-not $targetOs) { throw "OS must not be empty." }
if (-not $targetArch) { throw "CPU architecture must not be empty." }
if ($sbclArch -and $sbclArch -ne "unknown" -and $sbclArch -ne $targetArch) {
    throw "SBCL runtime architecture ($sbclArch) does not match target architecture ($targetArch); SBCL builds are native only. Use a matching SBCL or pass -Arch $sbclArch."
}
$platform = "$targetOs-$targetArch"
$version = Get-CommonHarnessVersion -Root $Root

$buildDir = Join-Path $Root "build"
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null
$configFile = Join-Path $buildDir "platform.env"
$values = [ordered]@{
    COMMON_HARNESS_VERSION = $version
    COMMON_HARNESS_OS = $targetOs
    COMMON_HARNESS_ARCH = $targetArch
    COMMON_HARNESS_PLATFORM = $platform
    COMMON_HARNESS_SBCL = $sbclPath
    COMMON_HARNESS_SBCL_VERSION = ($sbclVersion -join " ")
    COMMON_HARNESS_SBCL_ARCH = $sbclArch
    COMMON_HARNESS_CURL = $curlPath
    COMMON_HARNESS_RG = $(if ($rgCmd) { Get-CommandPath $rgCmd } else { "" })
    COMMON_HARNESS_PREFIX = $Prefix
    COMMON_HARNESS_CONFIG_DIR = $ConfigDir
}
Write-PlatformEnv -Path $configFile -Values $values

Write-Host "Configured Common Harness v$version"
Write-Host "  platform: $platform"
Write-Host "  sbcl:     $($sbclVersion -join ' ') ($sbclPath)"
Write-Host "  curl:     $curlPath"
if ($rgCmd) { Write-Host "  rg:       $(Get-CommandPath $rgCmd)" } else { Write-Host "  rg:       not found (optional)" }
Write-Host "  prefix:   $Prefix"
Write-Host "  config:   $ConfigDir"
Write-Host "Wrote $configFile"
