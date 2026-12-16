#!/bin/sh
# Configure, compile, build a native executable, and package a release archive.
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"
ROOT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)

usage() {
  cat <<EOF
Usage: $0 [options]

Build a standalone Common Harness executable for the host OS/architecture and
package it with settings/example skill assets.

Options:
  --clean        Remove dist/ and build/ before building
  --no-package   Build the executable only; skip release directory/archive
  -h, --help     Show this help

Environment:
  COMMON_HARNESS_SBCL   SBCL executable to use
  SBCL                  Fallback SBCL executable name/path
EOF
}

CLEAN=0
PACKAGE=1
while [ $# -gt 0 ]; do
  case "$1" in
    --clean)
      CLEAN=1
      shift
      ;;
    --no-package)
      PACKAGE=0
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

if [ "$CLEAN" -eq 1 ]; then
  rm -rf "$ROOT_DIR/dist" "$ROOT_DIR/build"
fi

"$SCRIPT_DIR/config.sh" >/dev/null
. "$ROOT_DIR/build/platform.env"

"$SCRIPT_DIR/compile.sh"

SBCL_BIN="${COMMON_HARNESS_SBCL:-${SBCL:-sbcl}}"
mkdir -p "$ROOT_DIR/dist"
rm -f "$ROOT_DIR/dist/cm" \
      "$ROOT_DIR/dist/cm.exe" \
      "$ROOT_DIR/dist/common-harness" \
      "$ROOT_DIR/dist/common-harness.exe" \
      "$ROOT_DIR/dist/common-harness.bin" \
      "$ROOT_DIR/dist/common-harness.bin.exe"

"$SBCL_BIN" --script "$ROOT_DIR/build.lisp" --output "$ROOT_DIR/dist"

if [ "$COMMON_HARNESS_OS" = "windows" ]; then
  BINARY="$ROOT_DIR/dist/cm.exe"
else
  BINARY="$ROOT_DIR/dist/cm"
fi
[ -f "$BINARY" ] || die "expected binary was not built: $BINARY"
chmod 755 "$BINARY"
VERSION_OUTPUT=$("$BINARY" --version)
log "Executable: $BINARY ($VERSION_OUTPUT)"

if [ "$PACKAGE" -eq 1 ]; then
  PKG_NAME="common-harness-${COMMON_HARNESS_VERSION}-${COMMON_HARNESS_PLATFORM}"
  RELEASE_DIR="$ROOT_DIR/dist/release"
  PKG_DIR="$RELEASE_DIR/$PKG_NAME"
  rm -rf "$PKG_DIR"
  mkdir -p "$PKG_DIR/skills/code-review"
  cp "$BINARY" "$PKG_DIR/$(basename "$BINARY")"
  chmod 755 "$PKG_DIR/$(basename "$BINARY")"
  cp "$ROOT_DIR/settings.example.json" "$ROOT_DIR/README.md" "$PKG_DIR/"
  cp "$ROOT_DIR/skills/code-review/SKILL.md" "$PKG_DIR/skills/code-review/"
  cp "$SCRIPT_DIR/install.sh" "$PKG_DIR/install.sh"
  chmod 755 "$PKG_DIR/install.sh"
  if command -v tar >/dev/null 2>&1; then
    ARCHIVE="$RELEASE_DIR/$PKG_NAME.tar.gz"
    rm -f "$ARCHIVE"
    tar -czf "$ARCHIVE" -C "$RELEASE_DIR" "$PKG_NAME"
    log "Package dir: $PKG_DIR"
    log "Archive:     $ARCHIVE"
  else
    log "tar not found; package directory left at: $PKG_DIR"
  fi
fi
