#!/usr/bin/env bash
# Sourced by every step. Mirrors the variable layout of win-cross-ghc.sh.
set -eo pipefail

WORK="${WORK:-$HOME/gwc}"
WS="${GITHUB_WORKSPACE:?GITHUB_WORKSPACE unset}"
PROBE="$WS/.github/win-cross-probe"
RECIPE="$WS/recipe"
BP="$WORK/bp"             # native build env (zig, ghc, cabal, autotools)
WINHOST="$WORK/winhost"   # win-64 prefix: gmp libffi libiconv
WINTOOL="$WORK/wintool"   # win-64 prefix: m2w64 sysroot, gcc libs
DL="$WORK/dl"
SRCROOT="$WORK/src"
SRC="$SRCROOT/ghc-9.2.8"
BIN="$WORK/bin"
STUBS="$WORK/stubs"
LOGS="$WORK/logs"
T=x86_64-w64-mingw32
HJ="${HJ:-4}"
CP="$BP"

case "$(uname -s)" in
  Linux)
    case "$(uname -m)" in
      aarch64)
        ZPLAT=linux-aarch64
        NPFX=aarch64-conda-linux-gnu-
        BUILD_TRIPLE=aarch64-unknown-linux-gnu ;;
      *)
        ZPLAT=linux-64
        NPFX=x86_64-conda-linux-gnu-
        BUILD_TRIPLE=x86_64-unknown-linux-gnu ;;
    esac ;;
  Darwin)
    ZPLAT=osx-arm64
    # UNVERIFIED: conda-forge osx-arm64 compiler triple prefix
    NPFX=arm64-apple-darwin20.0.0-
    BUILD_TRIPLE=aarch64-apple-darwin ;;
  *) echo "unsupported OS"; exit 1 ;;
esac

# sysroot mode: zig takes headers/CRT from here (C only)
export ZIG_MINGW_SYSROOT="$WINTOOL/Library/x86_64-w64-mingw32/sysroot"

mkdir -p "$WORK" "$DL" "$SRCROOT" "$BIN" "$STUBS" "$LOGS"

clean_env() {
  unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS DEBUG_CFLAGS DEBUG_CXXFLAGS DEBUG_CPPFLAGS \
    CC CXX CPP LD AR AS NM RANLIB STRIP OBJCOPY OBJDUMP READELF SIZE STRINGS ADDR2LINE \
    ELFEDIT GPROF CXXFILT GCC GXX CC_FOR_BUILD CXX_FOR_BUILD CPP_FOR_BUILD \
    CFLAGS_FOR_BUILD CXXFLAGS_FOR_BUILD CPPFLAGS_FOR_BUILD LDFLAGS_FOR_BUILD LD_GOLD \
    build_alias host_alias target_alias CONDA_BUILD_SYSROOT
}

setup_env() {
  clean_env
  export PATH="$BIN:$BP/bin:$PATH"
  export CONDA_PREFIX="$BP"
  NATIVE_CC="$BP/bin/${NPFX}clang"
  NATIVE_CXX="$BP/bin/${NPFX}clang++"
  NATIVE_LD="$BP/bin/${NPFX}ld"
  NATIVE_AR="$BP/bin/${NPFX}ar"
  BOOT_GHC="$BP/bin/ghc"
  export CC_STAGE0="$NATIVE_CC" LD_STAGE0="$NATIVE_LD" AR_STAGE0="$NATIVE_AR" CXX_STAGE0="$NATIVE_CXX"
  export GHC="$BOOT_GHC" PYTHON="$BP/bin/python" M4="$BP/bin/m4"
  export CABAL="$BP/bin/cabal" CABAL_DIR="$WORK/cabal-home"
  export MergeObjsCmd="$BIN/$T-ld"
  mkdir -p "$CABAL_DIR"
}

# cross_compiling=yes is inherited by library ./configure runs spawned by Cabal
hrun() {
  local tag="$1"; shift
  [ -n "${HADRIAN:-}" ] || HADRIAN="$(cat "$WORK/hadrian.path" 2>/dev/null)"
  [ -x "$HADRIAN" ] || { echo "FAIL: hadrian binary not found (HADRIAN='$HADRIAN', $WORK/hadrian.path)"; return 1; }
  echo "---- hadrian [$tag] $* ($(date +%T))"
  cross_compiling=yes "$HADRIAN" -j"$HJ" --directory "$SRC" "$@" \
    --flavour=quickest --docs=none --progress-info=none \
    '*.*.cabal.configure.opts += --configure-option=--build='"$BUILD_TRIPLE" \
    2>&1 | tee -a "$LOGS/hadrian-$tag.log"
}

# stage1 libs whose configure is probed (hadrian package dirs under libraries/)
PROBE_LIBS=(base process directory time ghc-bignum)

cross_ok() { # <config.log>
  grep -A1 'checking whether we are cross compiling' "$1" | grep -q 'result: yes' && return 0
  grep -qE "cross_compiling='yes'|checking whether we are cross compiling\.\.\. yes" "$1"
}
