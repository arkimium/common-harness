#!/bin/sh
# Download and install a pre-built Common Harness release binary for this host.
set -eu

REPO="arkimium/common-harness"
DEFAULT_API_URL="https://api.github.com/repos/$REPO/releases/latest"
DEFAULT_DOWNLOAD_BASE="https://github.com/$REPO/releases/download"
DEFAULT_LATEST_URL="https://arkimium.github.io/common-harness/latest"
DEFAULT_MIRROR_PREFIX="https://gh-proxy.com/"
INTEL_MAC_WARNING="The experimental maintenance for this architecture package will end in April 2027, after which maintenance updates for this architecture will no longer be provided. We apologize for any inconvenience caused."

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '%s\n' "$*"
}

usage() {
  cat <<EOF
Usage: $0 [options]

Detect this host's OS/CPU architecture, download the matching pre-built
Common Harness release asset from GitHub, verify its SHA-256 checksum when
SHA256SUMS is published, and install it for the current user.

Options:
  --version VER      Release version (default: latest GitHub release; "latest" allowed; pre-releases need the exact version)
  --prefix DIR       Install prefix; binary goes to DIR/bin (default: \$PREFIX or ~/.local)
  --config-dir DIR   Config dir (default: \$COMMON_HARNESS_CONFIG_DIR or \$XDG_CONFIG_HOME/common-harness)
  --os OS            Override detected OS (linux, macos, ...)
  --arch ARCH        Override detected CPU architecture (x86_64, arm64, ...)
  --base-url URL     Override release download base URL
  --api-url URL      Override GitHub release API URL used for "latest"
  --latest-url URL   Override fallback latest-version URL
  --no-config        Install only the executable; do not create settings/skills
  --dry-run          Print the detected platform, asset URL, and paths without downloading
  -h, --help         Show this help

Environment:
  COMMON_HARNESS_RELEASE_VERSION, COMMON_HARNESS_RELEASE_API_URL,
  COMMON_HARNESS_RELEASE_DOWNLOAD_BASE, COMMON_HARNESS_LATEST_URL,
  COMMON_HARNESS_RELEASE_MIRROR_PREFIX, PREFIX, COMMON_HARNESS_CONFIG_DIR.

Examples:
  curl -fsSL https://arkimium.github.io/common-harness/install | sh
  curl -fsSL https://arkimium.github.io/common-harness/install | sh -s -- --version 0.0.5-patch5
EOF
}

normalize_os() {
  _value=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$_value" in
    linux*) printf 'linux' ;;
    darwin*|macos*|osx*) printf 'macos' ;;
    freebsd*) printf 'freebsd' ;;
    openbsd*) printf 'openbsd' ;;
    netbsd*) printf 'netbsd' ;;
    dragonfly*) printf 'dragonfly' ;;
    sunos*|solaris*) printf 'solaris' ;;
    mingw*|msys*|cygwin*|windows*|winnt*) printf 'windows' ;;
    *) printf '%s' "$_value" ;;
  esac
}

normalize_arch() {
  _value=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$_value" in
    x86_64|amd64|x64|x86-64) printf 'x86_64' ;;
    arm64|aarch64) printf 'arm64' ;;
    armv7*|armv8l|arm) printf 'arm' ;;
    i386|i486|i586|i686|x86) printf 'x86' ;;
    ppc64le) printf 'ppc64le' ;;
    ppc64) printf 'ppc64' ;;
    riscv64) printf 'riscv64' ;;
    s390x) printf 's390x' ;;
    loongarch64|loongarch|loong64|la64) printf 'loongarch64' ;;
    *) printf '%s' "$_value" ;;
  esac
}

detect_os() {
  _uname=$(uname -s 2>/dev/null || printf 'unknown')
  normalize_os "$_uname"
}

detect_arch() {
  _os=$(uname -s 2>/dev/null || printf 'unknown')
  if [ "$_os" = "Darwin" ]; then
    _arm64=$(sysctl -in hw.optional.arm64 2>/dev/null || true)
    _translated=$(sysctl -in sysctl.proc_translated 2>/dev/null || true)
    if [ "$_arm64" = "1" ] || [ "$_translated" = "1" ]; then
      printf 'arm64'
      return
    fi
  fi
  _uname=$(uname -m 2>/dev/null || printf 'unknown')
  normalize_arch "$_uname"
}

require_curl() {
  command -v curl >/dev/null 2>&1 || die "curl is required to download pre-built binaries."
}

VERSION="${COMMON_HARNESS_RELEASE_VERSION:-}"
API_URL="${COMMON_HARNESS_RELEASE_API_URL:-$DEFAULT_API_URL}"
DOWNLOAD_BASE="${COMMON_HARNESS_RELEASE_DOWNLOAD_BASE:-$DEFAULT_DOWNLOAD_BASE}"
LATEST_URL="${COMMON_HARNESS_LATEST_URL:-$DEFAULT_LATEST_URL}"
MIRROR_PREFIX="${COMMON_HARNESS_RELEASE_MIRROR_PREFIX:-$DEFAULT_MIRROR_PREFIX}"
PREFIX="${PREFIX:-${HOME:-.}/.local}"
CONFIG_DIR="${COMMON_HARNESS_CONFIG_DIR:-${XDG_CONFIG_HOME:-${HOME:-.}/.config}/common-harness}"
OS_OPTION="${COMMON_HARNESS_OS:-}"
ARCH_OPTION="${COMMON_HARNESS_ARCH:-}"
NO_CONFIG=0
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      [ $# -ge 2 ] || die "--version needs a value"
      VERSION=$2
      shift 2
      ;;
    --prefix)
      [ $# -ge 2 ] || die "--prefix needs a directory"
      PREFIX=$2
      shift 2
      ;;
    --config-dir)
      [ $# -ge 2 ] || die "--config-dir needs a directory"
      CONFIG_DIR=$2
      shift 2
      ;;
    --os)
      [ $# -ge 2 ] || die "--os needs a name"
      OS_OPTION=$2
      shift 2
      ;;
    --arch)
      [ $# -ge 2 ] || die "--arch needs a name"
      ARCH_OPTION=$2
      shift 2
      ;;
    --base-url)
      [ $# -ge 2 ] || die "--base-url needs a URL"
      DOWNLOAD_BASE=$2
      shift 2
      ;;
    --api-url)
      [ $# -ge 2 ] || die "--api-url needs a URL"
      API_URL=$2
      shift 2
      ;;
    --latest-url)
      [ $# -ge 2 ] || die "--latest-url needs a URL"
      LATEST_URL=$2
      shift 2
      ;;
    --no-config)
      NO_CONFIG=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (try --help)"
      ;;
  esac
done

if [ -n "$OS_OPTION" ]; then
  PLATFORM_OS=$(normalize_os "$OS_OPTION")
else
  PLATFORM_OS=$(detect_os)
fi
if [ -n "$ARCH_OPTION" ]; then
  PLATFORM_ARCH=$(normalize_arch "$ARCH_OPTION")
else
  PLATFORM_ARCH=$(detect_arch)
fi
[ -n "$PLATFORM_OS" ] || die "Could not detect the host OS; pass --os."
[ -n "$PLATFORM_ARCH" ] || die "Could not detect the host CPU architecture; pass --arch."

case "$PLATFORM_OS" in
  windows)
    die "Windows detected. Use scripts/install-release.ps1 from PowerShell instead."
    ;;
esac

PLATFORM="$PLATFORM_OS-$PLATFORM_ARCH"
case "$PLATFORM" in
  linux-x86_64|linux-arm64|linux-x86|linux-arm|linux-ppc64le|linux-riscv64|linux-loongarch64|macos-x86_64|macos-arm64) ;;
  *)
    die "Unsupported platform $PLATFORM. Supported platforms: linux-x86_64, linux-arm64, linux-x86, linux-arm, linux-ppc64le, linux-riscv64, linux-loongarch64, macos-x86_64, macos-arm64."
    ;;
esac

log "Detected OS:   $PLATFORM_OS"
log "Detected arch: $PLATFORM_ARCH"
if [ "$PLATFORM_OS" = "macos" ] && [ "$PLATFORM_ARCH" = "x86_64" ]; then
  log "Warning: $INTEL_MAC_WARNING"
fi

mirror_url() {
  _url=$1
  [ -n "${MIRROR_PREFIX:-}" ] || return 0
  case "${MIRROR_PREFIX:-}" in
    off|none|0) return 0 ;;
  esac
  case "$_url" in
    https://github.com/*|https://api.github.com/*|https://objects.githubusercontent.com/*)
      printf '%s%s\n' "${MIRROR_PREFIX%/}/" "$_url"
      ;;
  esac
}

lookup_latest_via_api() {
  _url=$1
  _response=$(curl --fail --silent --show-error --location \
      --connect-timeout 20 --max-time 45 \
      --header 'Accept: application/vnd.github+json' \
      --header 'User-Agent: common-harness-installer' \
      "$_url" 2>/dev/null) || return 1
  _tag=$(printf '%s\n' "$_response" \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    | head -n 1)
  [ -n "$_tag" ] || return 1
  _version=$(printf '%s' "$_tag" | sed 's/^[vV]//')
  case "$_version" in
    [0-9]*) printf '%s\n' "$_version"; return 0 ;;
    *) return 1 ;;
  esac
}

lookup_latest_via_url() {
  _url=$1
  [ -n "$_url" ] || return 1
  case "$_url" in
    *\?*) _fetch_url="$_url&ts=$(date +%s)" ;;
    *) _fetch_url="$_url?ts=$(date +%s)" ;;
  esac
  _response=$(curl --fail --silent --show-error --location \
      --connect-timeout 20 --max-time 30 \
      --header 'Cache-Control: no-cache' \
      --header 'User-Agent: common-harness-installer' \
      "$_fetch_url" 2>/dev/null) || return 1
  _tag=$(printf '%s\n' "$_response" | head -n 1 | tr -d '[:space:]' | sed 's/^[vV]//')
  case "$_tag" in
    [0-9]*) printf '%s\n' "$_tag"; return 0 ;;
    *) return 1 ;;
  esac
}

lookup_latest_via_redirect() {
  _release_url="https://github.com/$REPO/releases/latest"
  for _candidate in "$_release_url" "$(mirror_url "$_release_url")"; do
    [ -n "$_candidate" ] || continue
    _effective=$(curl --fail --silent --show-error --location --head \
        --connect-timeout 20 --max-time 45 \
        --output /dev/null --write-out '%{url_effective}' \
        --header 'User-Agent: common-harness-installer' \
        "$_candidate" 2>/dev/null) || continue
    _tag=${_effective##*/}
    case "$_tag" in
      v[0-9]*|V[0-9]*) printf '%s\n' "$_tag" | sed 's/^[vV]//'; return 0 ;;
    esac
  done
  return 1
}

lookup_latest_via_gh() {
  command -v gh >/dev/null 2>&1 || return 1
  _tag=$(gh release view --repo "$REPO" --json tagName --jq .tagName 2>/dev/null) || return 1
  _version=$(printf '%s' "$_tag" | sed 's/^[vV]//')
  case "$_version" in
    [0-9]*) printf '%s\n' "$_version"; return 0 ;;
    *) return 1 ;;
  esac
}

download_file() {
  _url=$1
  _dest=$2
  _max_time=${3:-300}
  if curl --fail --silent --show-error --location --retry 2 \
      --connect-timeout 20 --max-time "$_max_time" \
      --output "$_dest" "$_url"; then
    return 0
  fi
  _mirrored=$(mirror_url "$_url")
  if [ -n "$_mirrored" ] && [ "$_mirrored" != "$_url" ]; then
    log "Direct download failed; retrying via mirror: $_mirrored" >&2
    rm -f "$_dest"
    if curl --fail --silent --show-error --location --retry 2 \
        --connect-timeout 20 --max-time "$_max_time" \
        --output "$_dest" "$_mirrored"; then
      return 0
    fi
  fi
  return 1
}

if [ -z "$VERSION" ] || [ "$VERSION" = "latest" ]; then
  require_curl
  log "Looking up the latest Common Harness release..."
  if ! VERSION=$(lookup_latest_via_api "$API_URL"); then
    VERSION=""
    log "warning: could not fetch latest release metadata from GitHub API; trying fallback sources..." >&2
    _mirrored_api=$(mirror_url "$API_URL")
    if [ -n "$_mirrored_api" ]; then
      VERSION=$(lookup_latest_via_api "$_mirrored_api" || true)
    fi
    if [ -z "$VERSION" ]; then
      VERSION=$(lookup_latest_via_url "$LATEST_URL" || true)
    fi
    if [ -z "$VERSION" ]; then
      VERSION=$(lookup_latest_via_redirect || true)
    fi
    if [ -z "$VERSION" ]; then
      VERSION=$(lookup_latest_via_gh || true)
    fi
  fi
  [ -n "$VERSION" ] || die "Could not find the latest release from API, mirror, $LATEST_URL, redirect, or gh. Pass --version VER to install a specific release."
else
  VERSION=$(printf '%s' "$VERSION" | sed 's/^[vV]//')
fi
TAG="v$VERSION"
ASSET="common-harness-$VERSION-$PLATFORM.tar.gz"
URL="${DOWNLOAD_BASE%/}/$TAG/$ASSET"
CHECKSUM_URL="${DOWNLOAD_BASE%/}/$TAG/SHA256SUMS"
BIN_DIR="$PREFIX/bin"
INSTALL_BIN="$BIN_DIR/cm"

log "Platform:   $PLATFORM"
log "Release:    $TAG"
log "Asset:      $ASSET"
log "URL:        $URL"
log "Binary:     $INSTALL_BIN"
log "Config:     $CONFIG_DIR"

if [ "$DRY_RUN" -eq 1 ]; then
  log "Dry run: no files were downloaded or installed."
  exit 0
fi

require_curl
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/common-harness-install.XXXXXX") \
  || die "Could not create a temporary directory."
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT HUP INT TERM

ARCHIVE="$TMP_DIR/$ASSET"
log "Downloading $URL ..."
if ! download_file "$URL" "$ARCHIVE" 300; then
  die "Download failed. Make sure a pre-built binary exists for $PLATFORM in $TAG, or build from source with scripts/build.sh. Release page: https://github.com/$REPO/releases/tag/$TAG"
fi

CHECKSUM_FILE="$TMP_DIR/SHA256SUMS"
if download_file "$CHECKSUM_URL" "$CHECKSUM_FILE" 30 2>/dev/null; then
  EXPECTED=$(awk -v asset="$ASSET" '
    {
      name = $2
      sub(/^\*/, "", name)
      if (name == asset) { print $1; exit }
    }' "$CHECKSUM_FILE")
  [ -n "$EXPECTED" ] || die "SHA256SUMS does not contain an entry for $ASSET"
  if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL=$(sha256sum "$ARCHIVE" | awk '{print $1}')
  elif command -v shasum >/dev/null 2>&1; then
    ACTUAL=$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')
  else
    ACTUAL=""
  fi
  if [ -n "$ACTUAL" ]; then
    [ "$ACTUAL" = "$EXPECTED" ] || die "SHA-256 checksum mismatch for $ASSET (expected $EXPECTED, got $ACTUAL)"
    log "Verified SHA-256 checksum."
  else
    log "warning: no sha256sum/shasum found; skipping checksum verification."
  fi
fi

mkdir -p "$TMP_DIR/extract"
tar -xzf "$ARCHIVE" -C "$TMP_DIR/extract" \
  || die "Could not extract $ASSET (is tar available?)."

BINARY_PATH=""
for candidate in "$TMP_DIR/extract"/*/cm "$TMP_DIR/extract"/*/*/cm "$TMP_DIR/extract"/cm; do
  if [ -f "$candidate" ]; then
    BINARY_PATH=$candidate
    break
  fi
done
[ -n "$BINARY_PATH" ] || die "The release archive did not contain a cm executable."
PKG_DIR=$(dirname "$BINARY_PATH")

mkdir -p "$BIN_DIR"
cp "$BINARY_PATH" "$INSTALL_BIN"
chmod 755 "$INSTALL_BIN" 2>/dev/null || true
log "Installed executable: $INSTALL_BIN"

if [ "$NO_CONFIG" -eq 0 ]; then
  mkdir -p "$CONFIG_DIR"
  SETTINGS_FILE="$CONFIG_DIR/settings.json"
  if [ ! -f "$SETTINGS_FILE" ]; then
    SETTINGS_SOURCE=""
    if [ -f "$PKG_DIR/settings.json" ]; then
      SETTINGS_SOURCE="$PKG_DIR/settings.json"
    elif [ -f "$PKG_DIR/settings.example.json" ]; then
      SETTINGS_SOURCE="$PKG_DIR/settings.example.json"
    fi
    if [ -n "$SETTINGS_SOURCE" ]; then
      cp "$SETTINGS_SOURCE" "$SETTINGS_FILE"
      chmod 600 "$SETTINGS_FILE" 2>/dev/null || true
      log "Created config:       $SETTINGS_FILE"
    fi
  else
    log "Kept existing config: $SETTINGS_FILE"
  fi
  if [ -d "$PKG_DIR/skills" ]; then
    mkdir -p "$CONFIG_DIR/skills"
    for skill_dir in "$PKG_DIR"/skills/*/; do
      [ -d "$skill_dir" ] || continue
      skill_dir=${skill_dir%/}
      skill_name=$(basename "$skill_dir")
      if [ ! -e "$CONFIG_DIR/skills/$skill_name" ]; then
        cp -R "$skill_dir" "$CONFIG_DIR/skills/$skill_name"
        log "Installed skill:      $CONFIG_DIR/skills/$skill_name"
      fi
    done
  fi
fi

if VERSION_OUTPUT=$("$INSTALL_BIN" --version 2>&1); then
  log "Verified: $VERSION_OUTPUT"
else
  log "warning: installed binary could not be executed on this host: $VERSION_OUTPUT"
fi

if ! command -v curl >/dev/null 2>&1; then
  printf 'warning: curl was not found in PATH; provider requests require curl.\n' >&2
fi

case ":${PATH:-}:" in
  *":$BIN_DIR:"*) ;;
  *)
    log "Add $BIN_DIR to PATH to run cm from any directory:"
    log "  export PATH=\"$BIN_DIR:\$PATH\""
    ;;
esac
