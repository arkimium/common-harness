$ErrorActionPreference = "Stop"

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

function Get-HostOS {
    if ($IsWindows -or $env:OS -like "Windows*" -or $env:WINDIR) { return "windows" }
    if ($IsMacOS) { return "macos" }
    if ($IsLinux) { return "linux" }
    try {
        $name = (& uname -s 2>$null)
    } catch {
        $name = "unknown"
    }
    return Normalize-OS ([string]$name)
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

function Get-HostArch {
    $arch = $env:PROCESSOR_ARCHITEW6432
    if (-not $arch) { $arch = $env:PROCESSOR_ARCHITECTURE }
    if (-not $arch) {
        try {
            $arch = (& uname -m 2>$null)
        } catch {
            $arch = "unknown"
        }
    }
    return Normalize-Arch ([string]$arch)
}

function Get-CommonHarnessVersion {
    param([string]$Root)
    $settings = Join-Path $Root "src/settings.lisp"
    $text = Get-Content -Raw -Path $settings
    if ($text -match '\(defparameter\s+\+version\+\s+"([^"]+)"') {
        return $Matches[1]
    }
    throw "Could not read +version+ from $settings"
}

function Update-SessionPath {
    $parts = @()
    foreach ($source in @($env:Path, [Environment]::GetEnvironmentVariable("Path", "Machine"), [Environment]::GetEnvironmentVariable("Path", "User"))) {
        if ($source) {
            foreach ($entry in ($source -split ';')) {
                if ($entry -and ($entry.Trim() -ne "")) { $parts += $entry.Trim() }
            }
        }
    }
    $known = @()
    if ($env:LOCALAPPDATA) { $known += (Join-Path $env:LOCALAPPDATA "Programs\sbcl") }
    if ($env:USERPROFILE) { $known += (Join-Path $env:USERPROFILE "scoop\shims") }
    $known += "C:\Program Files\Steel Bank Common Lisp"
    $known += "C:\ProgramData\chocolatey\bin"
    foreach ($entry in $known) {
        if ((Test-Path -LiteralPath $entry) -and ($parts -notcontains $entry)) {
            $parts += $entry
        }
    }
    $env:Path = ($parts | Select-Object -Unique) -join ';'
}

function Find-SbclPath {
    param([string]$Requested)
    $candidate = $Requested
    if (-not $candidate) { $candidate = $env:COMMON_HARNESS_SBCL }
    if (-not $candidate) { $candidate = $env:SBCL }
    if (-not $candidate) { $candidate = "sbcl" }

    if ($candidate -match '[\\/]' -or $candidate -match '\.exe$') {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
        if (-not $Requested -and $env:Path) {
            $withoutExt = $candidate -replace '\.exe$', ''
            foreach ($entry in ($env:Path -split ';')) {
                if (-not $entry) { continue }
                foreach ($name in @($candidate, ($withoutExt + ".exe"))) {
                    $probe = Join-Path $entry $name
                    if (Test-Path -LiteralPath $probe -PathType Leaf) {
                        return (Resolve-Path -LiteralPath $probe).Path
                    }
                }
            }
        }
        return ""
    }

    foreach ($name in @($candidate, ($candidate + ".exe"))) {
        $cmd = @(Get-Command $name -CommandType Application -ErrorAction SilentlyContinue)
        if ($cmd.Count -eq 0) { $cmd = @(Get-Command $name -ErrorAction SilentlyContinue) }
        if ($cmd.Count -gt 0) { return (Get-CommandPath $cmd[0]) }
    }

    $fallbacks = @()
    if ($env:LOCALAPPDATA) {
        $fallbacks += (Join-Path $env:LOCALAPPDATA "Programs\sbcl\sbcl.exe")
    }
    $fallbacks += "C:\Program Files\Steel Bank Common Lisp\sbcl.exe"
    if ($env:USERPROFILE) {
        $fallbacks += (Join-Path $env:USERPROFILE "scoop\shims\sbcl.exe")
    }
    foreach ($probe in $fallbacks) {
        if (Test-Path -LiteralPath $probe -PathType Leaf) {
            return (Resolve-Path -LiteralPath $probe).Path
        }
    }
    return ""
}

function Find-CurlPath {
    foreach ($name in @("curl.exe", "curl")) {
        $cmd = @(Get-Command $name -CommandType Application -ErrorAction SilentlyContinue)
        if ($cmd.Count -gt 0) { return (Get-CommandPath $cmd[0]) }
    }
    if ($env:SystemRoot) {
        $systemCurl = Join-Path $env:SystemRoot "System32\curl.exe"
        if (Test-Path -LiteralPath $systemCurl -PathType Leaf) {
            return $systemCurl
        }
    }
    return ""
}

function Resolve-SbclPath {
    param([string]$Requested, [switch]$NoInstall)
    $candidate = $Requested
    if (-not $candidate) { $candidate = $env:COMMON_HARNESS_SBCL }
    if (-not $candidate) { $candidate = $env:SBCL }
    if (-not $candidate) { $candidate = "sbcl" }
    $found = Find-SbclPath -Requested $Requested
    if ($found) { return $found }
    $skipInstall = $NoInstall -or ($env:COMMON_HARNESS_NO_INSTALL_DEPS -eq "1")
    if (-not $skipInstall) {
        $installer = Join-Path $PSScriptRoot "install-deps.ps1"
        if (Test-Path -LiteralPath $installer) {
            & $installer -Sbcl $candidate
            $found = Find-SbclPath -Requested $Requested
            if ($found) { return $found }
        }
    }
    throw "SBCL not found ($candidate). Install SBCL 2.x or pass -Sbcl PATH."
}

function Resolve-CurlPath {
    param([switch]$NoInstall)
    $found = Find-CurlPath
    if ($found) { return $found }
    $skipInstall = $NoInstall -or ($env:COMMON_HARNESS_NO_INSTALL_DEPS -eq "1")
    if (-not $skipInstall) {
        $installer = Join-Path $PSScriptRoot "install-deps.ps1"
        if (Test-Path -LiteralPath $installer) {
            & $installer
            $found = Find-CurlPath
            if ($found) { return $found }
        }
    }
    throw "curl not found in PATH. curl is required at runtime."
}

function Get-CommandPath {
    param($Command)
    if ($Command.Source) { return $Command.Source }
    if ($Command.Path) { return $Command.Path }
    return $Command.Definition
}

function Write-PlatformEnv {
    param([string]$Path, [System.Collections.IDictionary]$Values)
    $lines = @("# Generated by scripts/config.ps1")
    foreach ($key in ($Values.Keys | Sort-Object)) {
        $lines += ("{0}={1}" -f $key, $Values[$key])
    }
    Set-Content -Path $Path -Value $lines -Encoding UTF8
}

function Read-PlatformEnv {
    param([string]$Path)
    $values = @{}
    if (Test-Path $Path) {
        foreach ($line in Get-Content -Path $Path) {
            if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
            $index = $line.IndexOf('=')
            $key = $line.Substring(0, $index).Trim()
            $value = $line.Substring($index + 1).Trim()
            $value = $value.Trim([char[]]"'")
            $values[$key] = $value
        }
    }
    return $values
}

function Get-SbclRuntimeArch {
    param([string]$SbclPath)
    if (-not $SbclPath -or -not (Test-Path -LiteralPath $SbclPath)) { return "" }
    $program = "(progn (write (cond ((member :arm64 *features*) 'arm64) ((member :aarch64 *features*) 'arm64) ((member :x86-64 *features*) 'x86-64) ((member :x86 *features*) 'x86) ((member :arm *features*) 'arm) ((member :ppc64 *features*) (if (member :little-endian *features*) 'ppc64le 'ppc64)) ((member :ppc *features*) 'ppc) ((member :riscv64 *features*) 'riscv64) ((member :riscv *features*) 'riscv64) ((member :s390x *features*) 's390x) ((member :loongarch64 *features*) 'loongarch64) ((member :loongarch *features*) 'loongarch64) (t 'unknown))) (terpri))"
    try {
        $output = & $SbclPath --noinform --non-interactive --eval $program 2>$null
    } catch {
        return ""
    }
    $lines = @($output | Where-Object { $_ -is [string] -and $_.Trim() -ne "" })
    if ($lines.Count -eq 0) { return "" }
    $raw = ([string]$lines[$lines.Count - 1]).Trim()
    if (-not $raw) { return "" }
    return (Normalize-Arch $raw)
}
