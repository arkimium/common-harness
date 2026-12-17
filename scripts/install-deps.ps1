param(
    [string]$Sbcl = "",
    [switch]$DryRun,
    [switch]$Force,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "common.ps1")

if ($Help) {
    Write-Host @"
Usage: scripts/install-deps.ps1 [options]

Install missing Common Harness dependencies (SBCL 2.x and curl) using winget,
scoop, or Chocolatey when available.

Options:
  -Sbcl PATH   SBCL executable/name to check (default: COMMON_HARNESS_SBCL, SBCL, sbcl)
  -DryRun      Print planned install commands without running them
  -Force       Install even when dependencies are already present
  -Help        Show this help
"@
    exit 0
}

$sbclPath = Find-SbclPath -Requested $Sbcl
$curlPath = Find-CurlPath
$needSbcl = $Force -or (-not $sbclPath)
$needCurl = $Force -or (-not $curlPath)

if (-not $needSbcl -and -not $needCurl) {
    exit 0
}

$missing = @()
if ($needSbcl) { $missing += "SBCL" }
if ($needCurl) { $missing += "curl" }
Write-Host ("Missing dependencies: " + ($missing -join ", "))
Write-Host "Installing dependencies with the host package manager..."

$customSbclPath = ($Sbcl -and ($Sbcl -match '[\\/]'))
if ($needSbcl -and $customSbclPath -and -not (Test-Path -LiteralPath $Sbcl)) {
    throw "Requested SBCL executable not found: $Sbcl. Install SBCL 2.x or pass -Sbcl PATH."
}

function Invoke-Manager {
    param(
        [string]$Command,
        [string[]]$Arguments
    )
    if (($Command -match '[\\/]') -and (Test-Path -LiteralPath $Command)) {
        $resolved = $Command
    } else {
        $cmd = Get-Command $Command -ErrorAction SilentlyContinue
        if (-not $cmd) { return $false }
        $resolved = Get-CommandPath $cmd
    }
    if (-not $resolved) { return $false }
    if ($DryRun) {
        Write-Host ("+ " + $resolved + " " + ($Arguments -join " "))
        return $true
    }
    Write-Host ("+ " + $resolved + " " + ($Arguments -join " "))
    try {
        & $resolved @Arguments
        return $true
    } catch {
        Write-Host ("  install command failed: " + $_.Exception.Message)
        return $false
    }
}

function Get-WingetCommand {
    if ($env:LOCALAPPDATA) {
        $candidate = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }
    $cmd = Get-Command winget -CommandType Application -ErrorAction SilentlyContinue
    if ($cmd) { return (Get-CommandPath $cmd) }
    return $null
}

function Invoke-PackageInstall {
    param(
        [string]$WingetId,
        [string]$ScoopName,
        [string]$ChocoName,
        [scriptblock]$Verify
    )
    if ($DryRun) {
        $winget = Get-WingetCommand
        if ($winget) {
            Write-Host ("+ " + $winget + " install --id " + $WingetId + " --exact --silent --accept-package-agreements --accept-source-agreements")
        } elseif (Get-Command scoop -ErrorAction SilentlyContinue) {
            Write-Host ("+ scoop install " + $ScoopName)
        } elseif (Get-Command choco -ErrorAction SilentlyContinue) {
            Write-Host ("+ choco install " + $ChocoName + " -y --no-progress")
        } else {
            Write-Host ("No winget, scoop, or choco found for " + $WingetId)
        }
        return $true
    }

    $winget = Get-WingetCommand
    if ($winget) {
        [void](Invoke-Manager -Command $winget -Arguments @(
            "install", "--id", $WingetId, "--exact", "--silent",
            "--accept-package-agreements", "--accept-source-agreements"
        ))
        Update-SessionPath
        if (& $Verify) { return $true }
    }

    $scoop = Get-Command scoop -ErrorAction SilentlyContinue
    if ($scoop) {
        [void](Invoke-Manager -Command "scoop" -Arguments @("install", $ScoopName))
        Update-SessionPath
        if (& $Verify) { return $true }
    }

    $choco = Get-Command choco -ErrorAction SilentlyContinue
    if ($choco) {
        [void](Invoke-Manager -Command "choco" -Arguments @("install", $ChocoName, "-y", "--no-progress"))
        Update-SessionPath
        if (& $Verify) { return $true }
    }
    return $false
}

if ($needSbcl) {
    $installed = Invoke-PackageInstall -WingetId "SBCL.SBCL" -ScoopName "sbcl" -ChocoName "sbcl" -Verify {
        -not [string]::IsNullOrEmpty((Find-SbclPath -Requested $Sbcl))
    }
    if (-not $DryRun -and -not $installed) {
        throw "Could not install SBCL automatically (tried winget, scoop, and Chocolatey). Install SBCL 2.x manually or pass -Sbcl PATH."
    }
}
if ($needCurl) {
    $installed = Invoke-PackageInstall -WingetId "cURL.cURL" -ScoopName "curl" -ChocoName "curl" -Verify {
        -not [string]::IsNullOrEmpty((Find-CurlPath))
    }
    if (-not $DryRun -and -not $installed) {
        throw "Could not install curl automatically (tried winget, scoop, and Chocolatey). Install curl manually."
    }
}

if (-not $DryRun) {
    Update-SessionPath
    if ($needSbcl -and -not (Find-SbclPath -Requested $Sbcl)) {
        throw "Dependency installation finished but SBCL is still not available. Install SBCL 2.x manually or pass -Sbcl PATH."
    }
    if ($needCurl -and -not (Find-CurlPath)) {
        throw "Dependency installation finished but curl is still not available. Install curl manually."
    }
    Write-Host "Dependencies installed."
}
