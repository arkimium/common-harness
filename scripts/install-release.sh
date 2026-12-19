#!/bin/sh
# Download and install a pre-built Common Harness release binary for this host.
set -eu

REPO="arkimium/common-harness"
DEFAULT_API_URL="https://api.github.com/repos/$REPO/releases/latest"
DEFAULT_DOWNLOAD_BASE="https://github.com/$REPO/releases/download"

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
  --no-config        Install only the executable; do not create settings/skills
  --dry-run          Print the detected platform, asset URL, and paths without downloading
  -h, --help         Show this help

Environment:
  COMMON_HARNESS_RELEASE_VERSION, COMMON_HARNESS_RELEASE_API_URL,
  COMMON_HARNESS_RELEASE_DOWNLOAD_BASE, PREFIX, COMMON_HARNESS_CONFIG_DIR.

Examples:
  curl -fsSL https://arkimium.github.io/common-harness/install | sh
  curl -fsSL https://arkimium.github.io/common-harness/install | sh -s -- --version 0.0.4-patch3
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
  _uname=$(uname -m 2>/dev/null || printf 'unknown')
  normalize_arch "$_uname"
}

require_curl() {
  command -v curl >/dev/null 2>&1 || die "curl is required to download pre-built binaries."
}

VERSION="${COMMON_HARNESS_RELEASE_VERSION:-}"
API_URL="${COMMON_HARNESS_RELEASE_API_URL:-$DEFAULT_API_URL}"
DOWNLOAD_BASE="${COMMON_HARNESS_RELEASE_DOWNLOAD_BASE:-$DEFAULT_DOWNLOAD_BASE}"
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

if [ -z "$VERSION" ] || [ "$VERSION" = "latest" ]; then
  require_curl
  log "Looking up the latest Common Harness release..."
  RELEASE_JSON=$(curl --fail --silent --show-error --location \
      --connect-timeout 20 --max-time 45 \
      --header 'Accept: application/vnd.github+json' \
      --header 'User-Agent: common-harness-installer' \
      "$API_URL") || die "Could not fetch the latest release from $API_URL"
  VERSION=$(printf '%s\n' "$RELEASE_JSON" \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    | head -n 1 \
    | sed 's/^[vV]//')
  [ -n "$VERSION" ] || die "Could not read tag_name from the GitHub release API response."
else
  VERSION=$(printf '%s' "$VERSION" | sed 's/^[vV]//')
fi

PLATFORM="$PLATFORM_OS-$PLATFORM_ARCH"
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
if ! curl --fail --silent --show-error --location --retry 2 \
    --connect-timeout 20 --max-time 300 \
    --output "$ARCHIVE" "$URL"; then
  die "Download failed. Make sure a pre-built binary exists for $PLATFORM in $TAG, or build from source with scripts/build.sh. Release page: https://github.com/$REPO/releases/tag/$TAG"
fi

CHECKSUM_FILE="$TMP_DIR/SHA256SUMS"
if curl --fail --silent --show-error --location --connect-timeout 15 --max-time 30 \
    --output "$CHECKSUM_FILE" "$CHECKSUM_URL" 2>/dev/null; then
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
