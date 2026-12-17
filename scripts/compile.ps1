param(
    [string]$Sbcl = "",
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

if ($Help) {
    Write-Host "Usage: scripts/compile.ps1 [-Sbcl PATH]"
    exit 0
}

$Root = Split-Path -Parent $PSScriptRoot
$envFile = Join-Path $Root "build/platform.env"
if (-not (Test-Path $envFile)) {
    & (Join-Path $PSScriptRoot "config.ps1")
}
$cfg = Read-PlatformEnv -Path $envFile
$sbclPath = $Sbcl
if (-not $sbclPath) { $sbclPath = $cfg["COMMON_HARNESS_SBCL"] }
if (-not $sbclPath -or -not (Test-Path -LiteralPath $sbclPath)) {
    $sbclPath = Resolve-SbclPath -Requested $Sbcl
}

& $sbclPath --script (Join-Path $PSScriptRoot "compile.lisp")
if ($LASTEXITCODE -ne 0) {
    throw "compile failed with exit code $LASTEXITCODE"
}
