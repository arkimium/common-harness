param(
    [string]$Prefix = "",
    [string]$ConfigDir = "",
    [string]$Source = "",
    [switch]$NoConfig,
    [switch]$Help
)

$ErrorActionPreference = "Stop"

if ($Help) {
    Write-Host @"
Usage: scripts/install.ps1 [options]

Install the Common Harness executable and create initial configuration only
when it does not already exist.

Options:
  -Prefix DIR      Install prefix; binary goes to DIR\bin (default: LOCALAPPDATA\Programs\common-harness)
  -ConfigDir DIR   Config directory (default: COMMON_HARNESS_CONFIG_DIR or APPDATA\common-harness)
  -Source DIR      Directory containing cm.exe
  -NoConfig        Install only the executable
  -Help            Show this help
"@
    exit 0
}

$scriptDir = $PSScriptRoot
$hasPackageBinary = ((Test-Path (Join-Path $scriptDir "cm.exe")) -or (Test-Path (Join-Path $scriptDir "cm")) -or (Test-Path (Join-Path $scriptDir "common-harness.exe")) -or (Test-Path (Join-Path $scriptDir "common-harness")))
if ($hasPackageBinary) {
    $defaultSource = $scriptDir
    $assetDir = $scriptDir
    $root = $scriptDir
} else {
    $root = Split-Path -Parent $scriptDir
    $defaultSource = Join-Path $root "dist"
    $assetDir = $root
}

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

if ($Source) {
    $sourceDir = (Resolve-Path $Source).Path
    if (Test-Path (Join-Path $sourceDir "settings.example.json")) {
        $assetDir = $sourceDir
    }
} else {
    $sourceDir = $defaultSource
}
if (-not (Test-Path $sourceDir)) {
    throw "build output directory not found: $sourceDir (run scripts\build.ps1 first)"
}

$binName = "cm.exe"
$sourceBinary = $null
if (Test-Path (Join-Path $sourceDir $binName)) {
    $sourceBinary = Join-Path $sourceDir $binName
} elseif (Test-Path (Join-Path $sourceDir "cm")) {
    $binName = "cm"
    $sourceBinary = Join-Path $sourceDir "cm"
} elseif (Test-Path (Join-Path $sourceDir "common-harness.exe")) {
    $sourceBinary = Join-Path $sourceDir "common-harness.exe"
} elseif (Test-Path (Join-Path $sourceDir "common-harness")) {
    $binName = "cm"
    $sourceBinary = Join-Path $sourceDir "common-harness"
} else {
    throw "no built executable in $sourceDir (run scripts\build.ps1 first)"
}

$binDir = Join-Path $Prefix "bin"
New-Item -ItemType Directory -Force -Path $binDir | Out-Null
Copy-Item -Force $sourceBinary (Join-Path $binDir $binName)
Write-Host "Installed executable: $(Join-Path $binDir $binName)"

if (-not $NoConfig) {
    New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
    $settingsPath = Join-Path $ConfigDir "settings.json"
    if (-not (Test-Path $settingsPath)) {
        $settingsSource = Join-Path $assetDir "settings.json"
        if (-not (Test-Path -LiteralPath $settingsSource)) {
            $settingsSource = Join-Path $assetDir "settings.example.json"
        }
        if (Test-Path -LiteralPath $settingsSource) {
            Copy-Item -Force $settingsSource $settingsPath
            Write-Host "Created config:       $settingsPath"
        }
    } else {
        Write-Host "Kept existing config: $settingsPath"
    }
    $skillsSource = Join-Path $assetDir "skills"
    if (Test-Path -LiteralPath $skillsSource) {
        $skillsDir = Join-Path $ConfigDir "skills"
        New-Item -ItemType Directory -Force -Path $skillsDir | Out-Null
        foreach ($skill in (Get-ChildItem -Directory -LiteralPath $skillsSource)) {
            $skillTarget = Join-Path $skillsDir $skill.Name
            if (-not (Test-Path -LiteralPath $skillTarget)) {
                Copy-Item -Recurse -Force $skill.FullName $skillTarget
                Write-Host "Installed skill:      $skillTarget"
            }
        }
    }
}

$curlCmd = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue
if (-not $curlCmd) {
    $curlCmd = Get-Command curl -CommandType Application -ErrorAction SilentlyContinue
}
if (-not $curlCmd) {
    Write-Warning "curl was not found in PATH; provider requests require curl."
}

$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
$onPath = $false
if ($userPath) {
    foreach ($entry in ($userPath -split ';')) {
        if ($entry.TrimEnd('\') -ieq $binDir.TrimEnd('\')) { $onPath = $true; break }
    }
}
if (-not $onPath) {
    Write-Host "Add $binDir to your user PATH to run cm from any directory:"
    Write-Host "  [Environment]::SetEnvironmentVariable('Path', `"$binDir;`$env:Path`", 'User')"
}
