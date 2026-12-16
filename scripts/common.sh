#!/bin/sh
# Shared POSIX helpers for Common Harness build scripts.

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '%s\n' "$*"
}

detect_os() {
  uname_s=$(uname -s 2>/dev/null || printf 'unknown')
  case "$uname_s" in
    Linux*) printf 'linux' ;;
    Darwin*) printf 'macos' ;;
    MINGW*|MSYS*|CYGWIN*|Windows_NT*) printf 'windows' ;;
    FreeBSD*) printf 'freebsd' ;;
    OpenBSD*) printf 'openbsd' ;;
    NetBSD*) printf 'netbsd' ;;
    DragonFly*) printf 'dragonfly' ;;
    SunOS*) printf 'solaris' ;;
    *) printf '%s' "$uname_s" | tr '[:upper:]' '[:lower:]' ;;
  esac
}

detect_arch() {
  uname_m=$(uname -m 2>/dev/null || printf 'unknown')
  case "$uname_m" in
    x86_64|amd64|AMD64) printf 'x86_64' ;;
    arm64|aarch64|ARM64) printf 'arm64' ;;
    armv7*|armv8l|arm) printf 'arm' ;;
    i386|i486|i586|i686|x86) printf 'x86' ;;
    ppc64le) printf 'ppc64le' ;;
    ppc64) printf 'ppc64' ;;
    riscv64) printf 'riscv64' ;;
    s390x) printf 's390x' ;;
    *) printf '%s' "$uname_m" | tr '[:upper:]' '[:lower:]' ;;
  esac
}

read_version() {
  sed -n 's/^(defparameter +version+ "\([^"]*\)".*/\1/p' "$1/src/settings.lisp" | head -n 1
}

shell_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}
