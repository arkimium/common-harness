#!/bin/sh
# Compile all Common Harness Lisp sources via ASDF.
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"
ROOT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)

if [ -f "$ROOT_DIR/build/platform.env" ]; then
  . "$ROOT_DIR/build/platform.env"
fi

SBCL_BIN="${COMMON_HARNESS_SBCL:-${SBCL:-sbcl}}"
if [ ! -f "$ROOT_DIR/build/platform.env" ] || [ ! -x "$SBCL_BIN" ]; then
  "$SCRIPT_DIR/config.sh"
  . "$ROOT_DIR/build/platform.env"
  SBCL_BIN="${COMMON_HARNESS_SBCL:-${SBCL:-sbcl}}"
fi
[ -x "$SBCL_BIN" ] || die "SBCL not executable: $SBCL_BIN (run scripts/config.sh)"
exec "$SBCL_BIN" --script "$SCRIPT_DIR/compile.lisp"
