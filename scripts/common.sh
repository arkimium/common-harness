#!/bin/sh
# Shared POSIX helpers for Common Harness build scripts.

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '%s\n' "$*"
}

normalize_os() {
  _os_value=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$_os_value" in
    linux*) printf 'linux' ;;
    darwin*|macos*|osx*) printf 'macos' ;;
    mingw*|msys*|cygwin*|windows*|winnt*) printf 'windows' ;;
    freebsd*) printf 'freebsd' ;;
    openbsd*) printf 'openbsd' ;;
    netbsd*) printf 'netbsd' ;;
    dragonfly*) printf 'dragonfly' ;;
    sunos*|solaris*) printf 'solaris' ;;
    *) printf '%s' "$_os_value" ;;
  esac
}

detect_os() {
  uname_s=$(uname -s 2>/dev/null || printf 'unknown')
  normalize_os "$uname_s"
}

normalize_arch() {
  _arch_value=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$_arch_value" in
    x86_64|amd64|x64|x86-64) printf 'x86_64' ;;
    arm64|aarch64) printf 'arm64' ;;
    armv7*|armv8l|arm) printf 'arm' ;;
    i386|i486|i586|i686|x86) printf 'x86' ;;
    ppc64le) printf 'ppc64le' ;;
    ppc64) printf 'ppc64' ;;
    riscv64) printf 'riscv64' ;;
    s390x) printf 's390x' ;;
    loongarch64|loongarch|loong64|la64) printf 'loongarch64' ;;
    *) printf '%s' "$_arch_value" ;;
  esac
}

detect_arch() {
  uname_m=$(uname -m 2>/dev/null || printf 'unknown')
  normalize_arch "$uname_m"
}

read_version() {
  sed -n 's/^(defparameter +version+ "\([^"]*\)".*/\1/p' "$1/src/settings.lisp" | head -n 1
}

shell_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

sbcl_runtime_arch() {
  _sbcl_path=$1
  [ -n "$_sbcl_path" ] && [ -x "$_sbcl_path" ] || return 0
  _arch=$("$_sbcl_path" --noinform --non-interactive --eval \
    "(progn (write (cond ((member :arm64 *features*) 'arm64) ((member :aarch64 *features*) 'arm64) ((member :x86-64 *features*) 'x86-64) ((member :x86 *features*) 'x86) ((member :arm *features*) 'arm) ((member :ppc64 *features*) (if (member :little-endian *features*) 'ppc64le 'ppc64)) ((member :ppc *features*) 'ppc) ((member :riscv64 *features*) 'riscv64) ((member :riscv *features*) 'riscv64) ((member :s390x *features*) 's390x) ((member :loongarch64 *features*) 'loongarch64) ((member :loongarch *features*) 'loongarch64) (t 'unknown))) (terpri))" \
    2>/dev/null | tail -n 1 | tr '[:upper:]' '[:lower:]' | tr -d '\r')
  normalize_arch "$_arch"
}
