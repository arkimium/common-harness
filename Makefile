# Common Harness Makefile
#
# SBCL builds native executables: the output runs on the host OS/CPU.
# OS and ARCH default to host detection and can be overridden to correct
# detection or select platform tooling; they must match the host to build.
#
# Examples:
#   make build
#   make build OS=linux ARCH=x86_64
#   make build OS=windows ARCH=arm64 CLEAN=1 NO_PACKAGE=1
#   make install PREFIX=$HOME/.local CONFIG_DIR=$HOME/.config/common-harness
#   make help

SBCL ?= $(if $(COMMON_HARNESS_SBCL),$(COMMON_HARNESS_SBCL),sbcl)
POWERSHELL ?= powershell
CLEAN ?= 0
NO_PACKAGE ?= 0
ARGS ?=
BUILD_ARGS ?=
INSTALL_ARGS ?=

# --- Host detection ---------------------------------------------------------

ifneq (,$(filter Windows_NT,$(OS)))
  HOST_OS := windows
else ifneq (,$(or $(WINDIR),$(SystemRoot)))
  HOST_OS := windows
else
  UNAME_S := $(shell uname -s 2>/dev/null || echo unknown)
  ifneq (,$(filter Linux%,$(UNAME_S)))
    HOST_OS := linux
  else ifneq (,$(filter Darwin%,$(UNAME_S)))
    HOST_OS := macos
  else ifneq (,$(filter MINGW% MSYS% CYGWIN% Windows_NT%,$(UNAME_S)))
    HOST_OS := windows
  else ifneq (,$(filter FreeBSD%,$(UNAME_S)))
    HOST_OS := freebsd
  else ifneq (,$(filter OpenBSD%,$(UNAME_S)))
    HOST_OS := openbsd
  else ifneq (,$(filter NetBSD%,$(UNAME_S)))
    HOST_OS := netbsd
  else ifneq (,$(filter DragonFly%,$(UNAME_S)))
    HOST_OS := dragonfly
  else ifneq (,$(filter SunOS%,$(UNAME_S)))
    HOST_OS := solaris
  else
    HOST_OS := $(UNAME_S)
  endif
endif

ifeq ($(HOST_OS),windows)
  ifneq (,$(PROCESSOR_ARCHITEW6432))
    HOST_ARCH_RAW := $(PROCESSOR_ARCHITEW6432)
  else ifneq (,$(PROCESSOR_ARCHITECTURE))
    HOST_ARCH_RAW := $(PROCESSOR_ARCHITECTURE)
  else
    HOST_ARCH_RAW := $(shell uname -m 2>/dev/null || echo unknown)
  endif
else
  HOST_ARCH_RAW := $(shell uname -m 2>/dev/null || echo unknown)
endif

ifneq (,$(filter x86_64 amd64 x64 x86-64 AMD64 X86_64,$(HOST_ARCH_RAW)))
  HOST_ARCH := x86_64
else ifneq (,$(filter arm64 aarch64 ARM64 AArch64,$(HOST_ARCH_RAW)))
  HOST_ARCH := arm64
else ifneq (,$(filter arm armv7 armv7l armv8l ARM,$(HOST_ARCH_RAW)))
  HOST_ARCH := arm
else ifneq (,$(filter x86 i386 i486 i586 i686 I386 I686,$(HOST_ARCH_RAW)))
  HOST_ARCH := x86
else ifneq (,$(filter ppc64le PPC64LE,$(HOST_ARCH_RAW)))
  HOST_ARCH := ppc64le
else ifneq (,$(filter ppc64 PPC64,$(HOST_ARCH_RAW)))
  HOST_ARCH := ppc64
else ifneq (,$(filter riscv64 RISCV64,$(HOST_ARCH_RAW)))
  HOST_ARCH := riscv64
else ifneq (,$(filter s390x S390X,$(HOST_ARCH_RAW)))
  HOST_ARCH := s390x
else ifneq (,$(filter loongarch64 loongarch loong64 la64 LOONGARCH64 LOONGARCH LOONG64 LA64,$(HOST_ARCH_RAW)))
  HOST_ARCH := loongarch64
else
  HOST_ARCH := $(HOST_ARCH_RAW)
endif

# --- Target platform selection ---------------------------------------------

# Command-line OS=/ARCH= win; otherwise COMMON_HARNESS_OS/ARCH env;
# otherwise host detection. Normalize aliases to canonical script names.
ifeq ($(origin OS),command line)
  _TARGET_OS := $(OS)
else ifneq (,$(COMMON_HARNESS_OS))
  _TARGET_OS := $(COMMON_HARNESS_OS)
else
  _TARGET_OS := $(HOST_OS)
endif
ifeq ($(strip $(_TARGET_OS)),)
  _TARGET_OS := $(HOST_OS)
endif
OS := $(_TARGET_OS)
ifneq (,$(filter windows win win32 win64 Windows_NT Windows,$(OS)))
  OS := windows
else ifneq (,$(filter darwin macos osx Darwin macOS OSX,$(OS)))
  OS := macos
else ifneq (,$(filter linux Linux LINUX,$(OS)))
  OS := linux
else ifneq (,$(filter freebsd FreeBSD,$(OS)))
  OS := freebsd
else ifneq (,$(filter openbsd OpenBSD,$(OS)))
  OS := openbsd
else ifneq (,$(filter netbsd NetBSD,$(OS)))
  OS := netbsd
else ifneq (,$(filter dragonfly DragonFly,$(OS)))
  OS := dragonfly
else ifneq (,$(filter solaris sunos SunOS,$(OS)))
  OS := solaris
endif

ifeq ($(origin ARCH),command line)
  _TARGET_ARCH := $(ARCH)
else ifneq (,$(COMMON_HARNESS_ARCH))
  _TARGET_ARCH := $(COMMON_HARNESS_ARCH)
else
  _TARGET_ARCH := $(HOST_ARCH)
endif
ifeq ($(strip $(_TARGET_ARCH)),)
  _TARGET_ARCH := $(HOST_ARCH)
endif
ARCH := $(_TARGET_ARCH)
ifneq (,$(filter x86_64 amd64 x64 x86-64 AMD64 X86_64,$(ARCH)))
  ARCH := x86_64
else ifneq (,$(filter arm64 aarch64 ARM64 AArch64,$(ARCH)))
  ARCH := arm64
else ifneq (,$(filter arm armv7 armv7l armv8l ARM,$(ARCH)))
  ARCH := arm
else ifneq (,$(filter x86 i386 i486 i586 i686 I386 I686,$(ARCH)))
  ARCH := x86
else ifneq (,$(filter ppc64le PPC64LE,$(ARCH)))
  ARCH := ppc64le
else ifneq (,$(filter ppc64 PPC64,$(ARCH)))
  ARCH := ppc64
else ifneq (,$(filter riscv64 RISCV64,$(ARCH)))
  ARCH := riscv64
else ifneq (,$(filter s390x S390X,$(ARCH)))
  ARCH := s390x
else ifneq (,$(filter loongarch64 loongarch loong64 la64 LOONGARCH64 LOONGARCH LOONG64 LA64,$(ARCH)))
  ARCH := loongarch64
endif
PLATFORM := $(OS)-$(ARCH)

ifneq ($(OS),$(HOST_OS))
  $(warning requested OS=$(OS) differs from host OS=$(HOST_OS); SBCL builds native executables only)
endif
ifneq ($(ARCH),$(HOST_ARCH))
  $(warning requested ARCH=$(ARCH) differs from host ARCH=$(HOST_ARCH); SBCL builds native executables only)
endif

export COMMON_HARNESS_OS := $(OS)
export COMMON_HARNESS_ARCH := $(ARCH)

# --- Platform tooling and commands -----------------------------------------

ifeq ($(OS),windows)
  PYTHON ?= python
else
  PYTHON ?= python3
endif

ifeq ($(CLEAN),1)
  CLEAN_POSIX := --clean
  CLEAN_PWSH := -Clean
endif
ifeq ($(NO_PACKAGE),1)
  NO_PACKAGE_POSIX := --no-package
  NO_PACKAGE_PWSH := -NoPackage
endif

ifeq ($(OS),windows)
  PS_RUN := $(POWERSHELL) -NoProfile -ExecutionPolicy Bypass -File
  CONFIGURE := $(PS_RUN) scripts/config.ps1 -OS "$(OS)" -Arch "$(ARCH)" -Sbcl "$(SBCL)" \
    $(if $(PREFIX),-Prefix "$(PREFIX)") $(if $(CONFIG_DIR),-ConfigDir "$(CONFIG_DIR)") $(ARGS)
  COMPILE := $(PS_RUN) scripts/compile.ps1 -Sbcl "$(SBCL)"
  BUILD := $(PS_RUN) scripts/build.ps1 $(CLEAN_PWSH) $(NO_PACKAGE_PWSH) -Sbcl "$(SBCL)" \
    $(BUILD_ARGS) $(ARGS)
  INSTALL := $(PS_RUN) scripts/install.ps1 \
    $(if $(PREFIX),-Prefix "$(PREFIX)") $(if $(CONFIG_DIR),-ConfigDir "$(CONFIG_DIR)") \
    $(if $(SOURCE),-Source "$(SOURCE)") $(INSTALL_ARGS)
  CLEAN_DIRS := $(POWERSHELL) -NoProfile -Command "Remove-Item -Recurse -Force -ErrorAction SilentlyContinue dist,build"
  BUILD_HINT := PowerShell scripts
else
  CONFIGURE := ./scripts/config.sh --os "$(OS)" --arch "$(ARCH)" --sbcl "$(SBCL)" \
    $(if $(PREFIX),--prefix "$(PREFIX)") $(if $(CONFIG_DIR),--config-dir "$(CONFIG_DIR)") $(ARGS)
  COMPILE := ./scripts/compile.sh
  BUILD := ./scripts/build.sh $(CLEAN_POSIX) $(NO_PACKAGE_POSIX) $(BUILD_ARGS) $(ARGS)
  INSTALL := ./scripts/install.sh \
    $(if $(PREFIX),--prefix "$(PREFIX)") $(if $(CONFIG_DIR),--config-dir "$(CONFIG_DIR)") \
    $(if $(SOURCE),--source "$(SOURCE)") $(INSTALL_ARGS)
  CLEAN_DIRS := rm -rf dist build
  BUILD_HINT := POSIX scripts
endif

.PHONY: help run configure compile build release install unit integration test clean

help:
	@echo "Common Harness make targets ($(PLATFORM), $(BUILD_HINT))"
	@echo ""
	@echo "Targets:"
	@echo "  run           Run the harness from source with SBCL"
	@echo "  configure     Check dependencies and write build/platform.env"
	@echo "  compile       Compile Lisp sources via ASDF"
	@echo "  build         Build native executable and release package"
	@echo "  release       Alias for build"
	@echo "  install       Build, then install executable and initial config"
	@echo "  unit          Run unit tests"
	@echo "  integration   Run Python integration tests"
	@echo "  test          Run unit and integration tests"
	@echo "  clean         Remove dist/ and build/"
	@echo ""
	@echo "Options (override on the make command line):"
	@echo "  OS=NAME             Target OS: linux, macos, windows, *bsd (default: host)"
	@echo "  ARCH=NAME           Target CPU: x86_64, arm64, arm, x86, ppc64le, riscv64, s390x, loongarch64"
	@echo "  SBCL=PATH           SBCL executable (default: sbcl)"
	@echo "  PYTHON=PATH         Python executable for integration tests"
	@echo "  POWERSHELL=PATH     PowerShell executable for Windows targets"
	@echo "  CLEAN=1             Clean dist/build before building (build/release)"
	@echo "  NO_PACKAGE=1        Skip release directory/archive (build/release)"
	@echo "  PREFIX=DIR          Install prefix (configure/install)"
	@echo "  CONFIG_DIR=DIR      Config directory (configure/install)"
	@echo "  SOURCE=DIR          Built executable directory (install)"
	@echo "  ARGS='...'          Extra arguments for run/configure/build"
	@echo "  BUILD_ARGS='...'    Extra arguments for build"
	@echo "  INSTALL_ARGS='...'  Extra arguments for install"
	@echo ""
	@echo "Note: builds are native; OS/ARCH must match the host SBCL target."

run:
	$(SBCL) --script run.lisp $(ARGS)

configure:
	$(CONFIGURE)

compile:
	$(COMPILE)

build:
	$(BUILD)

release: build

install: build
	$(INSTALL)

unit:
	$(SBCL) --script tests/unit.lisp

integration:
	$(PYTHON) tests/integration.py

test: unit integration

clean:
	$(CLEAN_DIRS)
