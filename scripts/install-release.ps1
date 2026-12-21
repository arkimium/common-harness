param(
    [string]$Version = "",
    [string]$Prefix = "",
    [string]$ConfigDir = "",
    [string]$OS = "",
    [string]$Arch = "",
    [string]$BaseUrl = "",
    [string]$ApiUrl = "",
    [string]$LatestUrl = "",
    [string]$MirrorPrefix = "",
    [switch]$NoConfig,
    [switch]$DryRun,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
if ($PSVersionTable.PSVersion.Major -le 5) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

$Repo = "arkimium/common-harness"
$DefaultApiUrl = "https://api.github.com/repos/$Repo/releases/latest"
$DefaultDownloadBase = "https://github.com/$Repo/releases/download"
$DefaultLatestUrl = "https://arkimium.github.io/common-harness/latest"
$DefaultMirrorPrefix = "https://gh-proxy.com/"
$IntelMacWarning = "The experimental maintenance for this architecture package will end in April 2027, after which maintenance updates for this architecture will no longer be provided. We apologize for any inconvenience caused."

if ($Help) {
    Write-Host @"
Usage: scripts/install-release.ps1 [options]

Detect this host's OS/CPU architecture, download the matching pre-built
Common Harness release asset from GitHub, verify its SHA-256 checksum when
SHA256SUMS is published, and install it for the current user.

Options:
  -Version VER      Release version (default: latest GitHub release; "latest" allowed; pre-releases need the exact version)
  -Prefix DIR       Install prefix; binary goes to DIR\bin (default: LOCALAPPDATA\Programs\common-harness)
  -ConfigDir DIR    Config directory (default: APPDATA\common-harness)
  -OS OS            Override detected OS (windows, linux, macos, ...)
  -Arch ARCH        Override detected CPU architecture (x86_64, arm64, ...)
  -BaseUrl URL      Override release download base URL
  -ApiUrl URL       Override GitHub release API URL used for "latest"
  -LatestUrl URL    Override fallback latest-version URL
  -MirrorPrefix URL Override fallback download/API mirror prefix
  -NoConfig         Install only the executable; do not create settings/skills
  -DryRun           Print the detected platform, asset URL, and paths without downloading
  -Help             Show this help

Environment:
  COMMON_HARNESS_RELEASE_VERSION, COMMON_HARNESS_RELEASE_API_URL,
  COMMON_HARNESS_RELEASE_DOWNLOAD_BASE, COMMON_HARNESS_LATEST_URL,
  COMMON_HARNESS_RELEASE_MIRROR_PREFIX, COMMON_HARNESS_CONFIG_DIR,
  COMMON_HARNESS_PREFIX, PREFIX.

Examples:
  irm https://arkimium.github.io/common-harness/install.ps1 | iex
  & ([scriptblock]::Create((irm https://arkimium.github.io/common-harness/install.ps1))) -Version 0.0.5-patch5
"@
    exit 0
}

function Normalize-OS {
    param([string]$Name)
    $value = ([string]$Name).Trim().ToLowerInvariant()
    switch -Regex ($value) {
        '^linux' { return "linux" }
        '^(darwin|macos|osx)' { return "macos" }
        '^(mingw|msys|cygwin|windows|winnt)' { return "windows" }
        '^freebsd' { return "freebsd" }
        '^openbsd' { return "openbsd" }
        '^netbsd' { return "netbsd" }
        '^dragonfly' { return "dragonfly" }
        '^(sunos|solaris)' { return "solaris" }
        default { return $value }
    }
}

function Normalize-Arch {
    param([string]$Name)
    $value = ([string]$Name).Trim().ToLowerInvariant()
    switch -Regex ($value) {
        '^(x86_64|amd64|x64|x86-64)$' { return "x86_64" }
        '^(arm64|aarch64)$' { return "arm64" }
        '^(armv7.*|armv8l|arm)$' { return "arm" }
        '^(i386|i486|i586|i686|x86)$' { return "x86" }
        '^ppc64le$' { return "ppc64le" }
        '^ppc64$' { return "ppc64" }
        '^riscv64$' { return "riscv64" }
        '^s390x$' { return "s390x" }
        '^(loongarch64|loongarch|loong64|la64)$' { return "loongarch64" }
        default { return $value }
    }
}

function Get-PlatformOS {
    if ($OS) { return (Normalize-OS $OS) }
    if ($env:OS -eq "Windows_NT" -or $env:WINDIR) { return "windows" }
    if ($env:OSTYPE -match '^(darwin|macos|osx)') { return "macos" }
    if ($env:OSTYPE -match '^linux') { return "linux" }
    try {
        $uname = (& uname -s 2>$null)
        if ($uname) { return (Normalize-OS ([string]$uname)) }
    } catch { }
    return "windows"
}

function Get-PlatformArch {
    if ($Arch) { return (Normalize-Arch $Arch) }
    $osName = Get-PlatformOS
    if ($osName -eq "macos") {
        try {
            $armFlag = (& sysctl -in hw.optional.arm64 2>$null)
            if ([string]$armFlag -match '^\s*1\s*$') { return "arm64" }
        } catch { }
    }
    $raw = $env:PROCESSOR_ARCHITEW6432
    if (-not $raw) { $raw = $env:PROCESSOR_ARCHITECTURE }
    if ($raw) {
        $normalized = Normalize-Arch ([string]$raw)
        if ($normalized) { return $normalized }
    }
    try {
        $runtimeArch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture
        if ($runtimeArch) {
            $normalized = Normalize-Arch ([string]$runtimeArch)
            if ($normalized) { return $normalized }
        }
    } catch { }
    try {
        $unameArch = (& uname -m 2>$null)
        if ($unameArch) { return (Normalize-Arch ([string]$unameArch)) }
    } catch { }
    return "x86_64"
}

function Get-CurlCommand {
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $curl) {
        $curl = Get-Command curl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    return $curl
}

function Get-MirrorUrl {
    param([string]$Url)
    if (-not $MirrorPrefix) { return $null }
    if ($MirrorPrefix -in @("off", "none", "0")) { return $null }
    if ($Url -match '^https://(github\.com|api\.github\.com|objects\.githubusercontent\.com)/') {
        return (($MirrorPrefix.TrimEnd('/')) + "/" + $Url)
    }
    return $null
}

function Get-VersionFromTag {
    param([string]$Tag)
    $resolved = ([string]$Tag).Trim()
    $resolved = ($resolved -replace '^[vV]', '')
    if ($resolved -match '^[0-9]') { return $resolved }
    return $null
}

function Resolve-ReleaseVersion {
    param([string]$Requested)
    if ($Requested -and $Requested -ne "latest") {
        return ($Requested -replace '^[vV]', '')
    }
    Write-Host "Looking up the latest Common Harness release..."
    $errors = @()
    $headers = @{
        "User-Agent" = "common-harness-installer"
        "Accept" = "application/vnd.github+json"
    }
    $apiCandidates = @($ApiUrl)
    $mirroredApi = Get-MirrorUrl $ApiUrl
    if ($mirroredApi -and $mirroredApi -ne $ApiUrl) { $apiCandidates += $mirroredApi }
    foreach ($candidate in $apiCandidates) {
        try {
            $release = Invoke-RestMethod -Uri $candidate -Headers $headers -TimeoutSec 45
            $resolved = Get-VersionFromTag ([string]$release.tag_name)
            if ($resolved) { return $resolved }
            $errors += "API ${candidate}: response did not contain tag_name"
        } catch {
            $errors += "API ${candidate}: $($_.Exception.Message)"
        }
    }
    if ($LatestUrl) {
        try {
            $separator = if ($LatestUrl.Contains("?")) { "&" } else { "?" }
            $fetchUrl = $LatestUrl + $separator + "ts=" + (Get-Date -Format "yyyyMMddHHmmss")
            $latestHeaders = @{
                "User-Agent" = "common-harness-installer"
                "Cache-Control" = "no-cache"
            }
            $latestResponse = Invoke-WebRequest -Uri $fetchUrl -Headers $latestHeaders -UseBasicParsing -TimeoutSec 30
            $firstLine = (([string]$latestResponse.Content) -split "`r?`n" | Select-Object -First 1)
            $resolved = Get-VersionFromTag (([string]$firstLine).Trim())
            if ($resolved) { return $resolved }
            $errors += "latest URL ${LatestUrl}: response did not contain a version"
        } catch {
            $errors += "latest URL ${LatestUrl}: $($_.Exception.Message)"
        }
    }
    $curl = Get-CurlCommand
    if ($curl) {
        $curlPath = if ($curl.Source) { $curl.Source } else { $curl.Path }
        $nullDevice = if ($env:OS -eq "Windows_NT" -or $env:WINDIR) { "NUL" } else { "/dev/null" }
        $releaseUrl = "https://github.com/$Repo/releases/latest"
        $redirectCandidates = @($releaseUrl)
        $mirroredRelease = Get-MirrorUrl $releaseUrl
        if ($mirroredRelease -and $mirroredRelease -ne $releaseUrl) { $redirectCandidates += $mirroredRelease }
        foreach ($candidate in $redirectCandidates) {
            try {
                $effective = (& $curlPath --fail --silent --show-error --location --head `
                    --connect-timeout 20 --max-time 45 --output $nullDevice `
                    --write-out '%{url_effective}' --header 'User-Agent: common-harness-installer' `
                    $candidate 2>$null | Select-Object -Last 1)
                if ($LASTEXITCODE -eq 0 -and $effective) {
                    $tag = (([string]$effective).Trim() -replace '.*/', '')
                    $resolved = Get-VersionFromTag $tag
                    if ($resolved) { return $resolved }
                }
            } catch {
                $errors += "redirect ${candidate}: $($_.Exception.Message)"
            }
        }
    }
    $gh = Get-Command gh -ErrorAction SilentlyContinue
    if ($gh) {
        try {
            $tag = (& $gh.Source release view --repo $Repo --json tagName --jq .tagName 2>$null | Select-Object -First 1)
            $resolved = Get-VersionFromTag (([string]$tag).Trim())
            if ($resolved) { return $resolved }
        } catch {
            $errors += "gh: $($_.Exception.Message)"
        }
    }
    throw "Could not find the latest release from API, mirror, latest URL, redirect, or gh. Pass -Version VER to install a specific release. Details: $($errors -join '; ')"
}

function Download-File {
    param([string]$Url, [string]$Destination)
    $candidates = @($Url)
    $mirrored = Get-MirrorUrl $Url
    if ($mirrored -and $mirrored -ne $Url) { $candidates += $mirrored }
    $curl = Get-CurlCommand
    $curlPath = if ($curl) { if ($curl.Source) { $curl.Source } else { $curl.Path } } else { $null }
    $lastError = "Download failed: $Url"
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        $candidate = $candidates[$i]
        if ($i -gt 0) {
            Write-Host "Direct download failed; retrying via mirror: $candidate"
        }
        if (Test-Path -LiteralPath $Destination) {
            Remove-Item -Force -ErrorAction SilentlyContinue $Destination
        }
        try {
            if ($curlPath) {
                & $curlPath --fail --location --retry 2 --connect-timeout 20 --max-time 300 `
                    --silent --show-error --output $Destination $candidate
                if ($LASTEXITCODE -ne 0) {
                    throw "Download failed (curl exit $LASTEXITCODE): $candidate"
                }
            } else {
                $previousProgress = $ProgressPreference
                $ProgressPreference = "SilentlyContinue"
                try {
                    if ($PSVersionTable.PSVersion.Major -le 5) {
                        Invoke-WebRequest -Uri $candidate -OutFile $Destination -UseBasicParsing
                    } else {
                        Invoke-WebRequest -Uri $candidate -OutFile $Destination
                    }
                } finally {
                    $ProgressPreference = $previousProgress
                }
            }
            return
        } catch {
            $lastError = $_.Exception.Message
        }
    }
    throw $lastError
}

function Get-Sha256 {
    param([string]$Path)
    if (Get-Command Get-FileHash -ErrorAction SilentlyContinue) {
        return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $bytes = $sha.ComputeHash($stream)
        } finally {
            $stream.Dispose()
        }
        return ([System.BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

if (-not $Version) { $Version = $env:COMMON_HARNESS_RELEASE_VERSION }
if (-not $BaseUrl) { $BaseUrl = $env:COMMON_HARNESS_RELEASE_DOWNLOAD_BASE }
if (-not $ApiUrl) { $ApiUrl = $env:COMMON_HARNESS_RELEASE_API_URL }
if (-not $ApiUrl) { $ApiUrl = $DefaultApiUrl }
if (-not $BaseUrl) { $BaseUrl = $DefaultDownloadBase }
if (-not $LatestUrl) { $LatestUrl = $env:COMMON_HARNESS_LATEST_URL }
if (-not $LatestUrl) { $LatestUrl = $DefaultLatestUrl }
if (-not $MirrorPrefix) { $MirrorPrefix = $env:COMMON_HARNESS_RELEASE_MIRROR_PREFIX }
if (-not $MirrorPrefix) { $MirrorPrefix = $DefaultMirrorPrefix }

if (-not $Prefix) {
    if ($env:COMMON_HARNESS_PREFIX) { $Prefix = $env:COMMON_HARNESS_PREFIX }
    elseif ($env:PREFIX) { $Prefix = $env:PREFIX }
    elseif ($env:LOCALAPPDATA) { $Prefix = Join-Path $env:LOCALAPPDATA "Programs\common-harness" }
    elseif ($HOME) { $Prefix = Join-Path $HOME ".local" }
    else { $Prefix = ".local" }
}
if (-not $ConfigDir) {
    if ($env:COMMON_HARNESS_CONFIG_DIR) { $ConfigDir = $env:COMMON_HARNESS_CONFIG_DIR }
    elseif ($env:APPDATA) { $ConfigDir = Join-Path $env:APPDATA "common-harness" }
    elseif ($HOME) { $ConfigDir = Join-Path $HOME ".config/common-harness" }
    else { $ConfigDir = ".config/common-harness" }
}

$platformOs = Get-PlatformOS
$platformArch = Get-PlatformArch
if (-not $platformOs) { throw "Could not detect the host OS; pass -OS." }
if (-not $platformArch) { throw "Could not detect the host CPU architecture; pass -Arch." }
$platform = "$platformOs-$platformArch"
$supportedPlatforms = @(
    "linux-x86_64", "linux-arm64", "linux-x86", "linux-arm", "linux-ppc64le",
    "linux-riscv64", "linux-loongarch64", "macos-x86_64", "macos-arm64",
    "windows-x86_64", "windows-arm64"
)
if ($supportedPlatforms -notcontains $platform) {
    throw "Unsupported platform $platform. Supported platforms: $($supportedPlatforms -join ', ')."
}
Write-Host "Detected OS:   $platformOs"
Write-Host "Detected arch: $platformArch"
if ($platformOs -eq "macos" -and $platformArch -eq "x86_64") {
    Write-Host "Warning: $IntelMacWarning"
}

$resolvedVersion = Resolve-ReleaseVersion $Version
$tag = "v$resolvedVersion"
$archiveExt = if ($platformOs -eq "windows") { "zip" } else { "tar.gz" }
$binName = if ($platformOs -eq "windows") { "cm.exe" } else { "cm" }
$asset = "common-harness-$resolvedVersion-$platform.$archiveExt"
$baseTrimmed = $BaseUrl.TrimEnd('/')
$url = "$baseTrimmed/$tag/$asset"
$checksumUrl = "$baseTrimmed/$tag/SHA256SUMS"
$binDir = Join-Path $Prefix "bin"
$installedBinary = Join-Path $binDir $binName

Write-Host "Platform:   $platform"
Write-Host "Release:    $tag"
Write-Host "Asset:      $asset"
Write-Host "URL:        $url"
Write-Host "Binary:     $installedBinary"
Write-Host "Config:     $ConfigDir"

if ($DryRun) {
    Write-Host "Dry run: no files were downloaded or installed."
    exit 0
}

$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("common-harness-install-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
try {
    $archivePath = Join-Path $tmpDir $asset
    Write-Host "Downloading $url ..."
    try {
        Download-File -Url $url -Destination $archivePath
    } catch {
        throw "Download failed. Make sure a pre-built binary exists for $platform in $tag, or build from source with scripts\build.ps1. Release page: https://github.com/$Repo/releases/tag/$tag ($($_.Exception.Message))"
    }

    $checksumPath = Join-Path $tmpDir "SHA256SUMS"
    $checksumDownloaded = $false
    try {
        Download-File -Url $checksumUrl -Destination $checksumPath
        $checksumDownloaded = $true
    } catch {
        $checksumDownloaded = $false
    }
    if ($checksumDownloaded -and (Test-Path -LiteralPath $checksumPath)) {
        $expected = $null
        foreach ($line in (Get-Content -LiteralPath $checksumPath)) {
            if ($line -match '^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$') {
                if ($Matches[2] -eq $asset) {
                    $expected = $Matches[1].ToLowerInvariant()
                    break
                }
            }
        }
        if (-not $expected) {
            throw "SHA256SUMS does not contain an entry for $asset"
        }
        $actual = Get-Sha256 -Path $archivePath
        if ($actual -ne $expected) {
            throw "SHA-256 checksum mismatch for $asset (expected $expected, got $actual)"
        }
        Write-Host "Verified SHA-256 checksum."
    }

    $extractDir = Join-Path $tmpDir "extract"
    New-Item -ItemType Directory -Force -Path $extractDir | Out-Null
    if ($archiveExt -eq "zip") {
        Expand-Archive -Path $archivePath -DestinationPath $extractDir -Force
    } else {
        & tar -xzf $archivePath -C $extractDir
        if ($LASTEXITCODE -ne 0) {
            throw "Could not extract $asset (is tar available?)."
        }
    }

    $binary = Get-ChildItem -Path $extractDir -Recurse -File -Filter $binName | Select-Object -First 1
    if (-not $binary) {
        throw "The release archive did not contain a $binName executable."
    }
    $pkgDir = $binary.Directory.FullName

    New-Item -ItemType Directory -Force -Path $binDir | Out-Null
    Copy-Item -Force $binary.FullName $installedBinary
    Write-Host "Installed executable: $installedBinary"

    if (-not $NoConfig) {
        New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
        $settingsPath = Join-Path $ConfigDir "settings.json"
        if (-not (Test-Path -LiteralPath $settingsPath)) {
            $settingsSource = Join-Path $pkgDir "settings.json"
            if (-not (Test-Path -LiteralPath $settingsSource)) {
                $settingsSource = Join-Path $pkgDir "settings.example.json"
            }
            if (Test-Path -LiteralPath $settingsSource) {
                Copy-Item -Force $settingsSource $settingsPath
                Write-Host "Created config:       $settingsPath"
            }
        } elseif (Test-Path -LiteralPath $settingsPath) {
            Write-Host "Kept existing config: $settingsPath"
        }
        $skillsSource = Join-Path $pkgDir "skills"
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

    try {
        $versionOutput = (& $installedBinary --version 2>&1 | Select-Object -First 1)
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Verified: $versionOutput"
        } else {
            Write-Warning "installed binary could not be executed on this host: $versionOutput"
        }
    } catch {
        Write-Warning "installed binary could not be executed on this host: $($_.Exception.Message)"
    }

    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $curl) {
        $curl = Get-Command curl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if (-not $curl) {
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
} finally {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmpDir
}
