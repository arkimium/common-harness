#!/bin/sh
# Install a built Common Harness executable and initial user configuration.
set -eu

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

Install the Common Harness executable for the current user and create initial
configuration only when it does not already exist.

Options:
  --prefix DIR       Install prefix; binary is placed in DIR/bin (default: \$PREFIX or ~/.local)
  --config-dir DIR   Config dir (default: \$COMMON_HARNESS_CONFIG_DIR or \$XDG_CONFIG_HOME/common-harness)
  --source DIR       Directory containing cm or cm.exe
  --no-config        Install only the executable; do not create settings/skills
  -h, --help         Show this help
EOF
}

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ -f "$SCRIPT_DIR/cm" ] || [ -f "$SCRIPT_DIR/cm.exe" ]; then
  DEFAULT_SOURCE="$SCRIPT_DIR"
  DEFAULT_ASSETS="$SCRIPT_DIR"
else
  ROOT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
  DEFAULT_SOURCE="$ROOT_DIR/dist"
  DEFAULT_ASSETS="$ROOT_DIR"
fi

PREFIX="${PREFIX:-${HOME:-.}/.local}"
CONFIG_DIR="${COMMON_HARNESS_CONFIG_DIR:-${XDG_CONFIG_HOME:-${HOME:-.}/.config}/common-harness}"
SOURCE=""
NO_CONFIG=0

while [ $# -gt 0 ]; do
  case "$1" in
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
    --source)
      [ $# -ge 2 ] || die "--source needs a directory"
      SOURCE=$2
      shift 2
      ;;
    --no-config)
      NO_CONFIG=1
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

ASSET_DIR="$DEFAULT_ASSETS"
if [ -n "$SOURCE" ]; then
  SOURCE=$(CDPATH= cd -- "$SOURCE" 2>/dev/null && pwd) || die "source directory not found"
  if [ -f "$SOURCE/settings.example.json" ]; then
    ASSET_DIR="$SOURCE"
  fi
else
  SOURCE=$DEFAULT_SOURCE
fi
[ -d "$SOURCE" ] || die "build output directory not found: $SOURCE (run scripts/build.sh first)"

if [ -f "$SOURCE/cm" ]; then
  BINARY_NAME="cm"
elif [ -f "$SOURCE/cm.exe" ]; then
  BINARY_NAME="cm.exe"
elif [ -f "$SOURCE/common-harness" ]; then
  BINARY_NAME="cm"
  SOURCE_BINARY="$SOURCE/common-harness"
elif [ -f "$SOURCE/common-harness.exe" ]; then
  BINARY_NAME="cm.exe"
  SOURCE_BINARY="$SOURCE/common-harness.exe"
else
  die "no built executable in $SOURCE (run scripts/build.sh first)"
fi
SOURCE_BINARY="${SOURCE_BINARY:-$SOURCE/$BINARY_NAME}"

mkdir -p "$PREFIX/bin"
cp "$SOURCE_BINARY" "$PREFIX/bin/$BINARY_NAME"
chmod 755 "$PREFIX/bin/$BINARY_NAME" 2>/dev/null || true
log "Installed executable: $PREFIX/bin/$BINARY_NAME"

log "Config directory:     $CONFIG_DIR"

if [ "$NO_CONFIG" -eq 0 ]; then
  mkdir -p "$CONFIG_DIR"
  SETTINGS_FILE="$CONFIG_DIR/settings.json"
  if [ ! -f "$SETTINGS_FILE" ]; then
    SETTINGS_SOURCE=""
    if [ -f "$ASSET_DIR/settings.json" ]; then
      SETTINGS_SOURCE="$ASSET_DIR/settings.json"
    elif [ -f "$ASSET_DIR/settings.example.json" ]; then
      SETTINGS_SOURCE="$ASSET_DIR/settings.example.json"
    fi
    if [ -n "$SETTINGS_SOURCE" ]; then
      cp "$SETTINGS_SOURCE" "$SETTINGS_FILE"
      chmod 600 "$SETTINGS_FILE" 2>/dev/null || true
      log "Created config:       $SETTINGS_FILE"
    fi
  else
    log "Kept existing config: $SETTINGS_FILE"
  fi

  if [ -d "$ASSET_DIR/skills" ]; then
    mkdir -p "$CONFIG_DIR/skills"
    for skill_dir in "$ASSET_DIR"/skills/*/; do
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

if ! command -v curl >/dev/null 2>&1; then
  printf 'warning: curl was not found in PATH; provider requests require curl.\n' >&2
fi

case ":${PATH:-}:" in
  *":$PREFIX/bin:"*) ;;
  *)
    log "Add $PREFIX/bin to PATH to run cm from any directory:"
    log "  export PATH=\"$PREFIX/bin:\$PATH\""
    ;;
esac
