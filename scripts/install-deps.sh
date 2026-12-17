#!/bin/sh
# Install missing build/runtime dependencies (SBCL and curl) using the host
# package manager. Invoked automatically by config.sh/compile.sh when needed.
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$SCRIPT_DIR/common.sh"

SBCL_OPTION="${COMMON_HARNESS_SBCL:-${SBCL:-sbcl}}"
DRY_RUN=0
FORCE=0

usage() {
  cat <<EOF
Usage: $0 [options]

Install missing Common Harness dependencies (SBCL 2.x and curl) with the host
package manager.

Options:
  --sbcl PATH   SBCL executable/name to check (default: \$COMMON_HARNESS_SBCL, \$SBCL, sbcl)
  --dry-run     Print the commands that would be run without executing them
  --force       Install even when dependencies are already present
  -h, --help    Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --sbcl)
      [ $# -ge 2 ] || die "--sbcl needs an executable path"
      SBCL_OPTION=$2
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --force)
      FORCE=1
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

resolve_command() {
  case "$1" in
    */*)
      if [ -x "$1" ]; then printf '%s\n' "$1"; fi
      ;;
    *)
      command -v "$1" 2>/dev/null || true
      ;;
  esac
}

refresh_path() {
  for _dir in /usr/local/bin /opt/homebrew/bin /opt/local/bin "$HOME/.local/bin" "$HOME/.cargo/bin"; do
    case ":${PATH:-}:" in
      *":$_dir:"*) ;;
      *) [ -d "$_dir" ] && PATH="$_dir:$PATH" ;;
    esac
  done
  export PATH
}

NEED_SBCL=0
NEED_CURL=0
if [ "$FORCE" -eq 1 ] || [ -z "$(resolve_command "$SBCL_OPTION")" ]; then
  NEED_SBCL=1
fi
if [ "$FORCE" -eq 1 ] || [ -z "$(resolve_command curl)" ]; then
  NEED_CURL=1
fi

install_sbcl_darwin_x86_64() {
  case "$(uname -s 2>/dev/null || true):$(uname -m 2>/dev/null || true)" in
    Darwin:x86_64|Darwin:amd64) ;;
    *) return 1 ;;
  esac
  command -v curl >/dev/null 2>&1 || return 1
  command -v tar >/dev/null 2>&1 || return 1
  _sbcl_url="${COMMON_HARNESS_SBCL_DARWIN_X86_64_URL:-https://prdownloads.sourceforge.net/sbcl/sbcl-2.2.9-x86-64-darwin-binary.tar.bz2}"
  _install_root="${HOME:-/usr/local}/.local"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "+ curl --fail --location --output <sbcl.tar.bz2> $_sbcl_url"
    log "+ tar -xjf <sbcl.tar.bz2>"
    log "+ INSTALL_ROOT=$_install_root sh install.sh"
    return 0
  fi
  _sbcl_dir=$(mktemp -d "${TMPDIR:-/tmp}/common-harness-sbcl.XXXXXX") || return 1
  log "+ download $_sbcl_url"
  if ! curl --fail --location --retry 2 --connect-timeout 20 --max-time 300 \
      --silent --show-error --output "$_sbcl_dir/sbcl.tar.bz2" "$_sbcl_url"; then
    rm -rf "$_sbcl_dir"
    return 1
  fi
  if ! tar -xjf "$_sbcl_dir/sbcl.tar.bz2" -C "$_sbcl_dir"; then
    rm -rf "$_sbcl_dir"
    return 1
  fi
  _installer=$(find "$_sbcl_dir" -type f -name install.sh 2>/dev/null | head -n 1)
  if [ -z "$_installer" ]; then
    rm -rf "$_sbcl_dir"
    return 1
  fi
  log "+ INSTALL_ROOT=$_install_root sh install.sh"
  if ! (cd "$(dirname "$_installer")" && INSTALL_ROOT="$_install_root" sh ./install.sh); then
    rm -rf "$_sbcl_dir"
    return 1
  fi
  rm -rf "$_sbcl_dir"
  return 0
}

if [ "$NEED_SBCL" -eq 1 ] && install_sbcl_darwin_x86_64; then
  refresh_path
  if [ -n "$(resolve_command "$SBCL_OPTION")" ]; then
    NEED_SBCL=0
  fi
fi

if [ "$NEED_SBCL" -eq 0 ] && [ "$NEED_CURL" -eq 0 ]; then
  exit 0
fi

MISSING=""
[ "$NEED_SBCL" -eq 1 ] && MISSING="SBCL"
if [ "$NEED_CURL" -eq 1 ]; then
  MISSING="${MISSING:+$MISSING, }curl"
fi
log "Missing dependencies: $MISSING"
log "Installing dependencies with the host package manager..."

if [ -z "$(resolve_command "$SBCL_OPTION")" ] && [ "$SBCL_OPTION" != "sbcl" ]; then
  case "$SBCL_OPTION" in
    */*|*\\*)
      die "Requested SBCL executable not found: $SBCL_OPTION. Install SBCL 2.x or pass --sbcl PATH."
      ;;
  esac
fi

PKGS=""
if [ "$NEED_SBCL" -eq 1 ]; then
  PKGS="sbcl"
fi
if [ "$NEED_CURL" -eq 1 ]; then
  PKGS="${PKGS:+$PKGS }curl"
fi

run_cmd() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '+'
    for _arg in "$@"; do
      printf ' %s' "$_arg"
    done
    printf '\n'
    return 0
  fi
  log "+ $*"
  "$@"
}

SUDO=""
if [ "$(id -u 2>/dev/null || printf '1')" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
  SUDO="sudo"
fi

run_root() {
  if [ -n "$SUDO" ]; then
    run_cmd "$SUDO" "$@"
  else
    run_cmd "$@"
  fi
}

install_with_manager() {
  if command -v apt-get >/dev/null 2>&1; then
    run_root env DEBIAN_FRONTEND=noninteractive apt-get update || return 1
    run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y $PKGS || return 1
    return 0
  fi
  if command -v dnf >/dev/null 2>&1; then
    run_root dnf install -y $PKGS || return 1
    return 0
  fi
  if command -v yum >/dev/null 2>&1; then
    run_root yum install -y $PKGS || return 1
    return 0
  fi
  if command -v pacman >/dev/null 2>&1; then
    run_root pacman -Sy --noconfirm --needed $PKGS || return 1
    return 0
  fi
  if command -v zypper >/dev/null 2>&1; then
    run_root zypper --non-interactive install $PKGS || return 1
    return 0
  fi
  if command -v apk >/dev/null 2>&1; then
    run_root apk add --no-cache $PKGS || return 1
    return 0
  fi
  if command -v brew >/dev/null 2>&1; then
    run_cmd brew install $PKGS || return 1
    return 0
  fi
  if command -v pkg >/dev/null 2>&1; then
    run_root pkg install -y $PKGS || return 1
    return 0
  fi
  if command -v pkg_add >/dev/null 2>&1; then
    run_root pkg_add $PKGS || return 1
    return 0
  fi
  if command -v pkgin >/dev/null 2>&1; then
    run_root pkgin -y install $PKGS || return 1
    return 0
  fi
  if command -v xbps-install >/dev/null 2>&1; then
    run_root xbps-install -Sy $PKGS || return 1
    return 0
  fi
  if command -v eopkg >/dev/null 2>&1; then
    run_root eopkg install -y $PKGS || return 1
    return 0
  fi
  return 1
}

if [ "$DRY_RUN" -eq 0 ]; then
  if ! install_with_manager; then
    die "No supported package manager found (apt-get, dnf, yum, pacman, zypper, apk, brew, pkg, pkg_add, pkgin, xbps-install, eopkg). Install SBCL 2.x and curl manually."
  fi
  refresh_path
  if [ "$NEED_SBCL" -eq 1 ] && [ -z "$(resolve_command "$SBCL_OPTION")" ]; then
    die "Dependency installation finished but SBCL is still not available. Install SBCL 2.x manually or pass --sbcl PATH."
  fi
  if [ "$NEED_CURL" -eq 1 ] && [ -z "$(resolve_command curl)" ]; then
    die "Dependency installation finished but curl is still not available. Install curl manually."
  fi
  log "Dependencies installed."
else
  if ! install_with_manager; then
    die "No supported package manager found for dependency installation."
  fi
fi
