#!/usr/bin/env bash
# win-cross-ghc.sh - local prototype: cross-build GHC 9.2.8 for win-64
# (x86_64-w64-mingw32) on linux-64 or linux-aarch64, using zig cc as the mingw UCRT C toolchain.
# Stops at the first failing phase with a report. Re-runnable / resumable.
#
# USAGE
#   bash win-cross-ghc.sh                      # run all phases, resume from stamps
#   FROM=configure bash win-cross-ghc.sh       # force re-run from a phase onward
#   STOP_AFTER=stage1 bash win-cross-ghc.sh    # run phases up to and including stage1, then stop
#   WORK=/some/big/dir bash win-cross-ghc.sh   # alternative work dir (default below)
#   HJ=8 bash win-cross-ghc.sh                 # hadrian/cabal jobs (default 12)
#   GHC_FLAVOUR=quickest bash win-cross-ghc.sh # hadrian flavour (default perf+no_profiled_libs)
#   WRAP_IMAGE_BASE=0x10000 / WRAP_EXE_EXTRA="-Wl,--no-dynamicbase"  (read by the
#     gcc wrapper at run time; EXE_EXTRA is appended to every final EXE link)
#   Follow a running phase with: tail -f $WORK/logs/<phase>.log
# Phases: fetch extract winhost wintool wrappers ffi configure nativecfg hadrian stage1 stage2libs
#         stage2exe bindist package
#
# RECIPE (read-only source of patches/support files):
#   <repo root>/recipe (two levels above this script; override with RECIPE=...)
#   (base: upstream/v9.2.x, GHC 9.2.8, build 7: perf flavour, no profiled libs, static libffi)
#
# PATCHES (evaluated as target_platform=win-64, build_platform=linux-64 or linux-aarch64; recipe.yaml order, -p1)
#   make-alex-happy-optional, update-hadrian-cabal-project, rename-hp2ps-fp-for-aarch64,
#   fix-hsc2hs-wrapper-extra-args
#   skip-bindist-recache-crosscompile, fix-genapply-cross-target-regs   (included despite unix selector)
#   build-cross-stage2-programs         (build_platform != host_platform)
#   non-unix/: force-system-gmp-windows, add-ffi-include-dir-substitution,
#   fix-windows-thriomanager-include, skip-mingw-detection-error,
#   fix-windows-pei386-format, fix-hp2ps-utilities-stdlib, fix-windows-ucrt-environ,
#   disable-testsuite-timeout-windows, fix-hadrian-rts-gcc15-warnings,
#   fix-windows-consolehandler-labelthread   (not unix)
#   NOT applied: fix-no-pie-detection-configure (if: linux, target is win),
#                remove-dangerous-macos-linker-flags (if: osx)
#
# ASSUMPTIONS
#  1. Bootstrap = conda "ghc ==9.2.8" (the recipe's unix spec) and "cabal ==3.10.3.0";
#     the Windows-only "ghc-bootstrap ==9.2.8 *_4" is NOT used.
#  2. Stage0 (build machine) tools = conda gcc: ${BUILD_CONDA}-{cc,ld,ar} (BUILD_CONDA = <uname -m>-conda-linux-gnu).
#  3. All target tools are the wrappers in $WORK/bin. The gcc wrapper also adds
#     -isystem winhost/Library/include (and -L winhost/Library/lib on links), so
#     gmp.h/iconv.h resolve without editing GHC settings files.
#  4. S1_LINK from build.sh is NOT passed: in a cross build the stage1 programs are
#     linux ELF; the Windows exes (stage2) are linked through the gcc wrapper, which
#     already forces --image-base and links the mingw32_stubs/iob_compat stub libs.
#     libchkstk_ms is built (as build.sh does) but not linked (zig provides it).
#     (Only the static-libffi -optl-L part of S1_LINK is passed, see note 30.)
#  5. Hadrian dir convention: _build/stage0/bin holds the first-built (cross) compiler
#     and the native-runnable ghc-pkg; _build/stage1 holds the stage2 (Windows) exes.
#  6. configure is forced into cross mode (cross_compiling=yes): conftest executables are never run,
#     so wine is NOT required (it is only used by the opt-in WINE_SMOKE=1 smoke runs).
#  8. winhost import libs: libX.dll.a symlinks are created to *.lib files if absent.
#  9. Everything is stamped; wine uses a private WINEPREFIX in $WORK/wineprefix.
# 10. Fix: stage0 C/C++ = ${BUILD_CONDA}-clang/clang++ (bootstrap settings assume clang).
# 11. Fix: broken conda hsc2hs wrapper replaced by $WORK/bootbin/hsc2hs (--with-hsc2hs, hadrian build).
# 12. Fix: windres found via preset Windres/ac_cv_path_Windres (configure.ac:481); system.config
#     windres regex no longer eats the following line. Re-run: FROM=configure bash win-cross-ghc.sh
# 13. stage0 ghcautoconf.h comes from a native configure (mk/config.stage0.h) via a Generate.hs patch, because 9.2 hadrian uses the target config.h for every stage.
# 14. deriveConstants for Stage0 uses Stage1 (target) generated headers: the stage0 ghc lib must embed TARGET constants (deriveConstants --target-os mingw32 probes mingw-only types).
# 15. zig wrappers expand GHC @response files before classifying compile vs link and filtering flags.
# 16. Backslash #include paths (e.g. rts\\OSThreads.h) rewritten to '/' for a non-Windows build host; -Wno-macro-redefined for zig's _WIN32_WINNT default.
# 17. HAS_VISIBILITY_HIDDEN disabled for the mingw target (clang rejects hidden visibility on dllimport decls from mingw headers inside BeginPrivate.h).
# 18. rts/linker/PEi386.c nested comp() hoisted to file scope (GNU nested functions rejected by clang).
# 19. ld / Merge objects use GNU ld from conda binutils_impl_win-64 (fallback system binutils-mingw-w64): lld mingw has no -r.
# 20. Library configure scripts: add *windows* to mingw host case patterns (Cabal appends --host=x86_64-windows, which wins over hadrian's mingw triple).
# 21. Mixed-case Windows includes (e.g. <Windows.h>) are lowercased when only the lowercase name exists in zig's mingw headers (case-sensitive build host).
# 22. Hadrian Default.hs: Win32 vs unix chosen by TARGET os (anyTargetOs mingw32), not build host.
# 23. recache uses the cross ghc-pkg name (<triple>-ghc-pkg); warns instead of silently skipping.
# 24. windres = GNU windres from binutils_impl_win-64 (GHC 9.2 passes a quoted --preprocessor string that llvm-windres cannot split).
# 25. windres --preprocessor rewritten to an absolute zigcpp-rc script (GNU windres cannot spawn GHC's quoted preprocessor string: posix_spawnp (null)).
# 26. C and C preprocess go through the conda zig_win-64 (build 17086) driver x86_64-w64-mingw32-{gcc,cpp}
#     with ZIG_MINGW_SYSROOT (m2w64 sysroot headers + CRT; raw zig cc ignores that var). The driver drops
#     -Wl,--hash-size / --reduce-memory-overheads itself. C++ is refused in sysroot mode, so C++ only
#     goes through raw "zig c++" (bundled mingw), where the wrapper drops those flags itself.
# 27. -lmsvcrt is mapped to -lucrt for C (sysroot CRT is UCRT). For C++ (raw zig, its own UCRT CRT) the
#     wrapper drops -lmsvcrt/-lucrt to avoid a duplicate _tzset (zig libmingw32 vs msvcrt.lib).
#     Stubs define only _timezone/_tzname/__imp__timezone/__imp__tzname (+ __iob_func in iob_compat).
# 28. zig wrapper drops -Wl,-u,base_GHCziEventziThread_* (rts.cabal.in:268/349 forces this POSIX-only symbol for every OS; lld errors where GNU ld tolerates it). Recipe fix: guard those lines with if !os(windows).
# 29. Target exe extension for stage>=1 programs (hadrian patch); cross build skips stage2 libs (stage1 libs are the target libs) and builds only stage2 programs, as the recipe's cross lane does.
# 30. Static libffi (build.sh mingw_build_static_ffi / mingw_system_config / mingw_finalize_package_db):
#     phase ffi builds the in-tree libffi tarball with the same zig mingw C wrapper into $WORK/_ffi_inst;
#     configure/system.config point at it, -DFFI_STATIC_BUILD goes into CFLAGS/CPPFLAGS (setup_env),
#     -optl-L<_ffi_inst>/lib goes on every stage's link opts (HADRIAN_XSETTINGS), the package ships it as
#     lib/stubs/libffi_static.a and the rts conf is rewritten to extra-libraries ffi_static. No ffi DLL is
#     shipped. The conda libffi in winhost is only kept for the header/import-lib presence checks of
#     phase winhost (nothing links it).

set -u
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
HERE="$(dirname "$SELF")"
WORK="${WORK:-/var/tmp/ghc-win-cross-v92x-20261217}"
RECIPE="${RECIPE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/recipe}"
HJ="${HJ:-12}"
GHC_FLAVOUR="${GHC_FLAVOUR:-perf+no_profiled_libs}"
HVERBOSE="${HVERBOSE:-0}"   # 1: hadrian -V and no --progress-info=none (verbose dumps the whole env, incl. secrets, on failure)

# Build host detection (linux-64 or linux-aarch64); each value is overridable by env.
BUILD_ARCH="${BUILD_ARCH:-$(uname -m)}"
case "$BUILD_ARCH" in
  x86_64) BUILD_SUBDIR="${BUILD_SUBDIR:-linux-64}" ;;
  aarch64|arm64) BUILD_ARCH=aarch64; BUILD_SUBDIR="${BUILD_SUBDIR:-linux-aarch64}" ;;
  *) echo "FAIL: unsupported build host architecture '$BUILD_ARCH' (need x86_64 or aarch64; set BUILD_ARCH=)"; exit 1 ;;
esac
BUILD_GNU="${BUILD_GNU:-${BUILD_ARCH}-unknown-linux-gnu}"
BUILD_CONDA="${BUILD_CONDA:-${BUILD_ARCH}-conda-linux-gnu}"
echo "build host: BUILD_SUBDIR=$BUILD_SUBDIR BUILD_GNU=$BUILD_GNU BUILD_CONDA=$BUILD_CONDA"

# ------------------------------------------------------------------ outer shell
if [ "${WCG_INNER:-}" != "1" ]; then
  mkdir -p "$WORK" || { echo "cannot create WORK=$WORK"; exit 1; }
  avail_kb="$(df -Pk "$WORK" | awk 'NR==2{print $4}')"
  MIN_FREE_GB="${MIN_FREE_GB:-25}"
  if [ "${avail_kb:-0}" -lt $((MIN_FREE_GB * 1024 * 1024)) ]; then
    echo "FAIL: less than $MIN_FREE_GB GB free on the filesystem of $WORK ($((avail_kb / 1024 / 1024)) GB)"
    exit 1
  fi
  [ -d "$RECIPE" ] || { echo "FAIL: recipe dir missing: $RECIPE"; exit 1; }
  exec env WCG_INNER=1 WORK="$WORK" HJ="$HJ" GHC_FLAVOUR="$GHC_FLAVOUR" pixi exec \
    -c conda-forge/label/zig_dev -c conda-forge \
    -s "zig_impl_${BUILD_SUBDIR}" -s llvm-tools -s lld \
    -s "ghc==9.2.8" -s "cabal==3.10.3.0" \
    -s "gcc_${BUILD_SUBDIR}" -s "gxx_${BUILD_SUBDIR}" -s "clang_${BUILD_SUBDIR}" -s "clangxx_${BUILD_SUBDIR}" -s python -s perl -s autoconf -s automake \
    -s make -s m4 -s micromamba -s patch -s sed -s tar -s xz \
    -s binutils_impl_win-64 -s file -s pkgconf -s binutils -s gmp -s libffi -s libiconv -s ncurses -s curl \
    -- bash "$SELF"
fi

# ------------------------------------------------------------------ inner shell
DL="$WORK/dl"; SRCROOT="$WORK/src"; SRC="$SRCROOT/ghc-9.2.8"
WINHOST="$WORK/winhost"; BIN="$WORK/bin"; STUBS="$WORK/stubs"
FFI_INST="$WORK/_ffi_inst"
FFI_EMPTY_LIBDIR="$WORK/_ffi_empty_libdir"
LOGS="$WORK/logs"; STAMPS="$WORK/stamps"; SMOKE="$WORK/smoke"
mkdir -p "$DL" "$SRCROOT" "$BIN" "$STUBS" "$LOGS" "$STAMPS" "$SMOKE"

# zig_win-64 (build 17086) env: its bin dir holds the C drivers x86_64-w64-mingw32-{gcc,cc,cpp} (the only
# zig entry points that honour ZIG_MINGW_SYSROOT) and raw zig (still used for C++). The hashed pixi exec
# env path is not known statically. zig_win-64 lives in its OWN pixi exec env (adding it to the main env
# made the solver change ghc/gcc and invalidated the cabal store), resolved here and cached in
# $WORK/zigwin.prefix (line 1: spec, line 2: prefix). Override: MINGW_DRIVER_DIR=/env/bin.
resolve_zigwin_prefix() {
  local spec="${ZIGWIN_SPEC:-zig_win-64=0.18.0=gnu_*_17086}" cf="$WORK/zigwin.prefix" cs cp2 p
  if [ -f "$cf" ]; then
    { IFS= read -r cs; IFS= read -r cp2; } < "$cf" || true
    if [ "${cs:-}" = "$spec" ] && [ -x "${cp2:-/nonexistent}/bin/x86_64-w64-mingw32-gcc" ]; then
      printf '%s\n' "$cp2"; return 0
    fi
  fi
  p="$(pixi exec -c conda-forge/label/zig_dev -c conda-forge -s "$spec" -- sh -c \
    'printf "%s\n" "${CONDA_PREFIX:-$(dirname "$(dirname "$(command -v x86_64-w64-mingw32-gcc)")")}"' | tail -n 1)"
  if [ -z "$p" ] || [ ! -x "$p/bin/x86_64-w64-mingw32-gcc" ]; then
    echo "FAIL: zig_win-64 env ($spec) resolved to '$p' without an executable bin/x86_64-w64-mingw32-gcc" >&2
    return 1
  fi
  printf '%s\n%s\n' "$spec" "$p" > "$cf"
  printf '%s\n' "$p"
}
if [ -z "${MINGW_DRIVER_DIR:-}" ]; then
  _zp="$(resolve_zigwin_prefix)" || { echo "FAIL: cannot resolve the zig_win-64 env; set MINGW_DRIVER_DIR=/env/bin"; exit 1; }
  MINGW_DRIVER_DIR="$_zp/bin"
fi
[ -n "${MINGW_DRIVER_DIR:-}" ] || { echo "FAIL: MINGW_DRIVER_DIR empty (zig_win-64 17086 env); set MINGW_DRIVER_DIR=/env/bin"; exit 1; }
MINGW_GCC="$MINGW_DRIVER_DIR/x86_64-w64-mingw32-gcc"
MINGW_CPP="$MINGW_DRIVER_DIR/x86_64-w64-mingw32-cpp"
for _d in "$MINGW_GCC" "$MINGW_CPP"; do
  [ -x "$_d" ] || { echo "FAIL: mingw C driver not executable: $_d (zig_win-64 17086 env; set MINGW_DRIVER_DIR=...)"; exit 1; }
done
# Raw zig (C++ only) comes from the same env; override with ZIG_PIN=/path/to/*-zig.
ZIG="${ZIG_PIN:-$MINGW_DRIVER_DIR/${BUILD_CONDA}-zig}"
[ -x "$ZIG" ] || [ -n "${ZIG_PIN:-}" ] || ! [ -x "$MINGW_DRIVER_DIR/zig" ] || ZIG="$MINGW_DRIVER_DIR/zig"
[ -x "$ZIG" ] || { echo "FAIL: zig not executable: $ZIG (set ZIG_PIN=...)"; exit 1; }
WINE="$(command -v wine || command -v wine64 || true)"
[ -n "$WINE" ] || WINE=/usr/bin/wine
if [ "$BUILD_ARCH" != x86_64 ]; then
  WINE=""
  echo "wine smoke skipped: non-x86_64 build host"
fi
BOOT_GHC="$(command -v ghc || true)"
CP="${CONDA_PREFIX:-$(dirname "$(dirname "$BOOT_GHC")")}"
NATIVE_CC="$(command -v ${BUILD_CONDA}-clang || command -v clang || true)"
NATIVE_CXX="$(command -v ${BUILD_CONDA}-clang++ || command -v clang++ || true)"
NATIVE_LD="$(command -v ${BUILD_CONDA}-ld || true)"
NATIVE_AR="$(command -v ${BUILD_CONDA}-ar || true)"
[ -n "$NATIVE_CC" ] || { echo "FAIL: no native clang (${BUILD_CONDA}-clang / clang) in the pixi env; bootstrap ghc 9.2.8 settings assume clang (add -s clang_${BUILD_SUBDIR})"; exit 1; }
for v in BOOT_GHC NATIVE_LD NATIVE_AR; do
  [ -n "${!v}" ] || { echo "FAIL: $v not found in the pixi env"; exit 1; }
done
T=x86_64-w64-mingw32

PHASES=(fetch extract winhost wintool wrappers ffi configure nativecfg hadrian stage1 stage2libs stage2exe bindist package)
PATCHES=(
  patches/make-alex-happy-optional.patch
  patches/update-hadrian-cabal-project.patch
  patches/rename-hp2ps-fp-for-aarch64.patch
  patches/fix-hsc2hs-wrapper-extra-args.patch
  patches/skip-bindist-recache-crosscompile.patch
  patches/fix-genapply-cross-target-regs.patch
  patches/build-cross-stage2-programs.patch
  patches/non-unix/force-system-gmp-windows.patch
  patches/non-unix/add-ffi-include-dir-substitution.patch
  patches/non-unix/fix-windows-thriomanager-include.patch
  patches/non-unix/skip-mingw-detection-error.patch
  patches/non-unix/fix-windows-pei386-format.patch
  patches/non-unix/fix-hp2ps-utilities-stdlib.patch
  patches/non-unix/fix-windows-ucrt-environ.patch
  patches/non-unix/disable-testsuite-timeout-windows.patch
  patches/non-unix/fix-hadrian-rts-gcc15-warnings.patch
  patches/non-unix/fix-windows-consolehandler-labelthread.patch
)

# ---------------------------------------------------------------- helpers
wine_run() {
  local wp="Z:${WORK//\//\\}\\winhost\\Library\\bin"
  env -u LD_LIBRARY_PATH WINEDEBUG="${WINE_DBG:--all}" WINEPREFIX="$WORK/wineprefix" \
    WINEDLLOVERRIDES="mscoree,mshtml=" WINEPATH="$wp" timeout 300 "$WINE" "$@"
}

wine_opt_in() { # wine smoke runs are optional: need WINE_SMOKE=1 and a wine binary; never fatal
  [ "${WINE_SMOKE:-0}" = 1 ] && [ -x "$WINE" ]
}

pe_check() { # <file>: succeed iff it is a PE32+ x86-64 executable/DLL (file(1), else objdump -f)
  local f="$1" d
  [ -f "$f" ] || return 1
  d="$(file -b "$f" 2>/dev/null || true)"
  case "$d" in *PE32+*x86-64*) return 0 ;; esac
  if command -v llvm-objdump >/dev/null 2>&1; then
    d="$(llvm-objdump -f "$f" 2>/dev/null || true)"
  elif command -v "$T-objdump" >/dev/null 2>&1; then
    d="$("$T-objdump" -f "$f" 2>/dev/null || true)"
  else
    echo "FAIL: pe_check: no PE-capable inspector (file(1) did not report PE32+, and neither llvm-objdump nor $T-objdump is available)"; exit 1
  fi
  case "$d" in *pei-x86-64*|*pe-x86-64*|*coff-x86-64*) return 0 ;; esac
  return 1
}

# Native conda activation vars must not leak into the target configure/build.
clean_env() {
  unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS DEBUG_CFLAGS DEBUG_CXXFLAGS DEBUG_CPPFLAGS \
    CC CXX CPP LD AR AS NM RANLIB STRIP OBJCOPY OBJDUMP READELF SIZE STRINGS ADDR2LINE \
    ELFEDIT GPROF CXXFILT GCC GXX CC_FOR_BUILD CXX_FOR_BUILD CPP_FOR_BUILD \
    CFLAGS_FOR_BUILD CXXFLAGS_FOR_BUILD CPPFLAGS_FOR_BUILD LDFLAGS_FOR_BUILD LD_GOLD \
    build_alias host_alias target_alias CONDA_BUILD_SYSROOT
}

setup_env() {
  clean_env
  # static libffi: the ffi.h declarations must not say dllimport (as build.sh mingw_system_config)
  export CFLAGS="-DFFI_STATIC_BUILD" CPPFLAGS="-DFFI_STATIC_BUILD"
  export PATH="$BIN:$PATH"
  export CC_STAGE0="$NATIVE_CC" LD_STAGE0="$NATIVE_LD" AR_STAGE0="$NATIVE_AR"
  [ -z "$NATIVE_CXX" ] || export CXX_STAGE0="$NATIVE_CXX"
  export GHC="$BOOT_GHC" PYTHON="$(command -v python)" M4="$(command -v m4)"
  export CABAL="$(command -v cabal)" CABAL_DIR="$WORK/cabal-home-$(basename "$CP")"
  export MergeObjsCmd="$BIN/$T-ld"
  mkdir -p "$CABAL_DIR"
}

sc_set() { K="$1" V="$2" perl -pi -e 's#^(\Q$ENV{K}\E[ \t]*=).*#$1 $ENV{V}#' "$SRC/hadrian/cfg/system.config"; }
sc_prepend() { K="$1" V="$2" perl -pi -e 's#^(\Q$ENV{K}\E[ \t]*=)#$1 $ENV{V}#' "$SRC/hadrian/cfg/system.config"; }

load_hadrian() {
  HADRIAN="$(cat "$STAMPS/hadrian.path" 2>/dev/null || true)"
  [ -x "$HADRIAN" ] || { echo "hadrian binary not recorded; run phase hadrian"; return 1; }
}

# Extra hadrian key=value settings (each ONE argv element). --build makes the library ./configure
# runs (Cabal passes --host only) cross compile without executing conftest.exe. The -optl-L entries
# put the static libffi dir first on every link (as build.sh S1_LINK does; its stage1 image-base/iob
# flags are deliberately NOT repeated here, see ASSUMPTIONS 4).
HADRIAN_XSETTINGS=(
  "*.*.cabal.configure.opts += --configure-option=--build=${BUILD_GNU}"
  # No stage0 key: stage0 context = programs the bootstrap linux ghc links (the stage1
  # cross compiler is a linux ELF); the win libffi.a there breaks it (___chkstk_ms).
  "stage1.*.ghc.link.opts += -optl-L$FFI_INST/lib"
  "stage2.*.ghc.link.opts += -optl-L$FFI_INST/lib"
)

hrun() {
  local tag="$1"; shift
  echo "---- hadrian [$tag] $* ($(date +%T))"
  # No cross_compiling=yes prefix: libraries/*/configure resets it to no, so only --build helps.
  if [ "${HVERBOSE:-0}" = 1 ]; then
    "$HADRIAN" -j"$HJ" -V --directory "$SRC" "$@" "${HADRIAN_XSETTINGS[@]}" "--flavour=$GHC_FLAVOUR" --docs=none
  else
    "$HADRIAN" -j"$HJ" --directory "$SRC" "$@" "${HADRIAN_XSETTINGS[@]}" "--flavour=$GHC_FLAVOUR" --docs=none --progress-info=none
  fi
}

native_ghcpkg() { # first executable of ghc-pkg / $T-ghc-pkg in stage0/bin; else first candidate
  local c
  for c in "$SRC/_build/stage0/bin/ghc-pkg" "$SRC/_build/stage0/bin/$T-ghc-pkg"; do
    [ -x "$c" ] && { echo "$c"; return 0; }
  done
  echo "$SRC/_build/stage0/bin/ghc-pkg"
}

recache() { # <package db dir>; non-fatal, warns instead of silently skipping
  local p rc=0; p="$(native_ghcpkg)"
  if [ ! -x "$p" ]; then echo "WARNING: recache skipped: no executable ghc-pkg ($p)"; return 0; fi
  if [ ! -d "$1" ]; then echo "WARNING: recache skipped: package db missing ($1)"; return 0; fi
  "$p" recache --package-db="$1" || rc=$?
  [ "$rc" -eq 0 ] || echo "WARNING: recache failed (exit $rc) for $1"
  return 0
}

# ---------------------------------------------------------------- phases
ph_fetch() {
  local url sha f
  url="https://downloads.haskell.org/~ghc/9.2.8/ghc-9.2.8-src.tar.xz"
  sha="$(awk '/^ +sha256:/{print $2; exit}' "$RECIPE/recipe.yaml")"
  [ -n "$sha" ] || { echo "no sha256 in recipe.yaml"; exit 1; }
  f="$DL/ghc-9.2.8-src.tar.xz"
  if [ ! -f "$f" ]; then
    curl -fL --retry 3 -o "$f.part" "$url"
    mv "$f.part" "$f"
  fi
  echo "$sha  $f" | sha256sum -c -
}

ph_extract() {
  local p
  rm -rf "$SRC"
  tar -xJf "$DL/ghc-9.2.8-src.tar.xz" -C "$SRCROOT"
  [ -d "$SRC" ] || { echo "extract failed: $SRC missing"; exit 1; }
  cd "$SRC"
  for p in "${PATCHES[@]}"; do
    echo "== patch $p"
    if ! patch -p1 --no-backup-if-mismatch -i "$RECIPE/$p"; then
      echo "PATCH FAILED: $p"
      exit 1
    fi
  done
}

ph_winhost() {
  local d f b l
  rm -rf "$WINHOST"
  micromamba create -y -r "$WORK/mamba-root" -p "$WINHOST" --platform win-64 \
    -c conda-forge --override-channels gmp libffi libiconv
  d="$WINHOST/Library/lib"
  for f in "$d"/*.lib; do
    [ -e "$f" ] || continue
    b="$(basename "$f" .lib)"
    case "$b" in lib*) l="$b.dll.a" ;; *) l="lib$b.dll.a" ;; esac
    [ -e "$d/$l" ] || ln -s "$(basename "$f")" "$d/$l"
  done
  for f in gmp.h ffi.h ffitarget.h iconv.h; do
    [ -f "$WINHOST/Library/include/$f" ] || { echo "missing header $f in winhost"; exit 1; }
  done
  strip_winhost_ffi_libs
  ls "$d"
}

# Remove the winhost libffi LINK libraries (import lib + libX.dll.a symlinks) so -lffi cannot resolve to
# ffi-8.dll (the target gcc wrapper adds -L<winhost>/Library/lib). Headers and Library/bin/ffi-8.dll stay.
# Idempotent: called from ph_winhost and from the start of ph_stage1/ph_stage2exe (winhost may be stamped).
strip_winhost_ffi_libs() {
  local d="$WINHOST/Library/lib" f removed=""
  for f in "$d"/*ffi*.lib "$d"/*ffi*.dll.a "$d"/*ffi*.a; do
    if [ -e "$f" ] || [ -L "$f" ]; then
      rm -f "$f"
      removed="$removed $(basename "$f")"
    fi
  done
  echo "winhost libffi link libs removed:${removed:- none found}"
}

gen_wrappers() {
  local t llvm
  mkdir -p "$BIN"
  { printf '#!/usr/bin/env bash\nZIG=%q\nMINGW_GCC=%q\nMINGW_CPP=%q\nWORK=%q\n' "$ZIG" "$MINGW_GCC" "$MINGW_CPP" "$WORK"
    cat <<'EOF'
mode="$1"; shift
orig=("$@")
cap_file() { # rotate <file> to <file>.1 once it exceeds ZIGWRAP_ARGS_MAX bytes (default 50 MB); never fails
  local s; s="$(stat -c %s "$1" 2>/dev/null || wc -c < "$1" 2>/dev/null)" || return 0
  [ "${s:-0}" -le "${ZIGWRAP_ARGS_MAX:-52428800}" ] || mv -f "$1" "$1.1" 2>/dev/null
  return 0
}
trace() { # final argv; never fails the wrapper
  { mkdir -p "$WORK/logs" \
    && cap_file "$WORK/logs/zigwrap.args" \
    && { printf '%s %s mode=%s link=%s query=%s ORIG: ' "$(date +%T.%N)" "${WRAP_NAME:-$(basename "$0")}" "$mode" "${link:-?}" "${query:-?}"
         printf '%q ' "${orig[@]}"; printf 'EXPANDED(%s) ' "${#exp[@]}"; printf 'FINAL: '; printf '%q ' "$@"; printf '\n'; } >> "$WORK/logs/zigwrap.args"; } 2>/dev/null || true
}
TRIPLE=x86_64-windows-gnu
INC="$WORK/winhost/Library/include"; LIB="$WORK/winhost/Library/lib"; STUBS="$WORK/stubs"
# ZIG_MINGW_SYSROOT mode (zig_win-64 0.18.0 build 17086): ONLY the conda drivers
# x86_64-w64-mingw32-{gcc,cc,cpp} honour it (raw zig cc/c++ never read it and silently fall back to
# zig's bundled mingw = known-bad). The driver runs clang --sysroot=<root>/usr -fuse-ld=lld, drops
# --hash-size / --reduce-memory-overheads and takes headers, stdio and CRT from the m2w64 sysroot
# (mingw-w64 13 headers + CRT the installed ghc.exe links against). <root> needs usr/include/_mingw.h
# and usr/lib/crt2.o. Do NOT pass -target to the driver (its name selects windows-gnu).
# -fno-sanitize=undefined avoids ~300 __ubsan_handle_* refs that m2w64 does not provide.
export ZIG_MINGW_SYSROOT="$WORK/wintool/Library/x86_64-w64-mingw32/sysroot"
GCCLIB="$WORK/wintool/Library/lib/gcc/x86_64-w64-mingw32/16.2.0"
cflags=(-fno-sanitize=undefined)
# Expand GHC @response files (one arg per line, double-quoted, \\ \" \n escaped;
# see compiler/GHC/SysTools/Process.hs runSomethingResponseFile). Unreadable file: keep @file as-is.
exp=()
for a in "${orig[@]}"; do
  if [ "${a#@}" != "$a" ] && [ -r "${a#@}" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [ -n "$line" ] || continue
      line="${line#\"}"; line="${line%\"}"
      line="${line//\\\\/$'\001'}"; line="${line//\\\"/\"}"; line="${line//\\n/$'\n'}"; line="${line//$'\001'/\\}"
      exp+=("$line")
    done < "${a#@}"
  else
    exp+=("$a")
  fi
done
args=(); link=1; query=0; pre=0; shared=0
if [ "${#orig[@]}" -eq 1 ]; then
  case "${orig[0]}" in --version|-v|-dumpversion|-dumpmachine) query=1 ;; esac
fi
n="${#exp[@]}"
for ((i = 0; i < n; i++)); do
  a="${exp[i]}"
  case "$a" in
    -Wl,--enable-auto-import|-Wl,--disable-auto-import) ;;
    -Wl,-u,base_GHCziEventziThread_*|-Wl,-u,_base_GHCziEventziThread_*) ;;
    -u)
      case "${exp[i+1]:-}" in
        base_GHCziEventziThread_*|_base_GHCziEventziThread_*) i=$((i+1)) ;;
        *) args+=("$a") ;;
      esac ;;
    -Wl,--disable-high-entropy-va|-Wl,--no-high-entropy-va) ;;
    -lucrt|-lmsvcrt)
      if [ "$mode" = c++ ]; then :  # C++ only: raw zig links its own UCRT CRT
      elif [ "$a" = -lmsvcrt ]; then args+=("-lucrt")  # the m2w64 sysroot CRT needs ucrt
      else args+=("$a"); fi ;;
    -lchkstk_ms|-fuse-ld=*) ;;
    -Wl,--hash-size=*|-Wl,--hash-size,*|-Wl,--reduce-memory-overheads)
      # the mingw driver drops these itself; raw zig (C++ only) rejects them
      if [ "$mode" != c++ ]; then args+=("$a"); fi ;;
    -Wl,--disable-dynamicbase) args+=("-Wl,--no-dynamicbase") ;;
    -c|-S|-E|-M|-MM) link=0; pre=1; args+=("$a") ;;
    -shared) link=0; shared=1; args+=("$a") ;;
    -r) link=0; args+=("$a") ;;
    -print-*|-\#\#\#) query=1; args+=("$a") ;;
    --target=*|-target=*) ;;
    -target|--target) i=$((i+1)) ;;
    *) args+=("$a") ;;
  esac
done
# C++ only: sysroot mode refuses C++ (exit 1 'ZIG_MINGW_SYSROOT mode supports C only'), so C++
# goes through raw "zig c++ -target x86_64-windows-gnu" with zig's bundled mingw (old path, from the
# pre-sysroot script: no -nostdinc since libc++ headers must stay reachable; no standalone lld link).
if [ "$mode" = c++ ]; then
  if [ "$query" = 1 ]; then
    final=("$ZIG" c++ -target "$TRIPLE" "${args[@]}")
  else
    post=()
    if [ "$link" = 1 ]; then
      post=(-L"$LIB" "-Wl,--image-base=${WRAP_IMAGE_BASE:-0x10000}")
      # shellcheck disable=SC2206
      [ -n "${WRAP_EXE_EXTRA:-}" ] && post+=(${WRAP_EXE_EXTRA})
      post+=(-L"$STUBS" -lmingw32_stubs -liob_compat)
    fi
    final=("$ZIG" c++ -target "$TRIPLE" -Wno-macro-redefined "${cflags[@]}" -isystem "$INC" "${args[@]}" "${post[@]}")
  fi
  trace "${final[@]}"
  exec "${final[@]}"
fi
# C: conda mingw drivers (ZIG_MINGW_SYSROOT exported above; no -target).
if [ "$mode" = cpp ]; then
  final=("$MINGW_CPP" "${cflags[@]}" -isystem "$INC" "${args[@]}")
  trace "${final[@]}"
  exec "${final[@]}"
fi
if [ "$query" = 1 ]; then
  final=("$MINGW_GCC" "${args[@]}")
  trace "${final[@]}"
  exec "${final[@]}"
fi
post=()
if [ "$link" = 1 ] || [ "$shared" = 1 ]; then
  post=(-L"$GCCLIB")
fi
if [ "$link" = 1 ]; then
  post+=(-L"$LIB" "-Wl,--image-base=${WRAP_IMAGE_BASE:-0x10000}")
  # shellcheck disable=SC2206
  [ -n "${WRAP_EXE_EXTRA:-}" ] && post+=(${WRAP_EXE_EXTRA})
  post+=(-L"$STUBS" -liob_compat)
fi
final=("$MINGW_GCC" -Wno-macro-redefined "${cflags[@]}" -isystem "$INC" "${args[@]}" "${post[@]}")
trace "${final[@]}"
exec "${final[@]}"
EOF
  } > "$BIN/.zigwrap"
  chmod +x "$BIN/.zigwrap"
  for t in gcc cc; do
    printf '#!/usr/bin/env bash\nWRAP_NAME=%q exec %q cc "$@"\n' "$T-$t" "$BIN/.zigwrap" > "$BIN/$T-$t"
  done
  for t in g++ c++; do
    printf '#!/usr/bin/env bash\nWRAP_NAME=%q exec %q c++ "$@"\n' "$T-$t" "$BIN/.zigwrap" > "$BIN/$T-$t"
  done
  printf '#!/usr/bin/env bash\nWRAP_NAME=%q exec %q cpp "$@"\n' "$T-cpp" "$BIN/.zigwrap" > "$BIN/$T-cpp"
  local gld="" c cp_="${CONDA_PREFIX:-$CP}"
  for c in "$cp_/bin/$T-ld" "$cp_"/bin/$T-ld.bfd "$cp_/$T/bin/ld" "/usr/bin/$T-ld"; do
    [ -x "$c" ] || continue
    case "$(readlink -f "$c")" in "$(readlink -f "$BIN")"/*) continue ;; esac
    gld="$c"; break
  done
  [ -n "$gld" ] || { echo "FAIL: no GNU mingw ld found (tried \$CONDA_PREFIX/bin/$T-ld, $T-ld.bfd, \$CONDA_PREFIX/$T/bin/ld, /usr/bin/$T-ld); binutils_impl_win-64 from conda-forge must be in the env (-s binutils_impl_win-64)"; return 1; }
  echo "GNU ld chosen: $gld"
  { printf '#!/usr/bin/env bash\nLLD=%q\nWORK=%q\n' "$gld" "$WORK"
    cat <<'EOF'
final=("$LLD" "$@")
cap_file() { # rotate <file> to <file>.1 once it exceeds ZIGWRAP_ARGS_MAX bytes (default 50 MB); never fails
  local s; s="$(stat -c %s "$1" 2>/dev/null || wc -c < "$1" 2>/dev/null)" || return 0
  [ "${s:-0}" -le "${ZIGWRAP_ARGS_MAX:-52428800}" ] || mv -f "$1" "$1.1" 2>/dev/null
  return 0
}
{ mkdir -p "$WORK/logs" \
  && cap_file "$WORK/logs/zigwrap.args" \
  && { printf '%s %s mode=ld link=- query=- ORIG: ' "$(date +%T.%N)" "$(basename "$0")"
       printf '%q ' "$@"; printf 'FINAL: '; printf '%q ' "${final[@]}"; printf '\n'; } >> "$WORK/logs/zigwrap.args"; } 2>/dev/null || true
exec "${final[@]}"
EOF
  } > "$BIN/$T-ld"
  chmod +x "$BIN/$T-ld"
  local nbig
  echo "GNU ld version: $("$gld" --version | head -1)"
  nbig="$("$gld" --help | grep -c pe-bigobj-x86-64)"
  echo "GNU ld pe-bigobj-x86-64 mentions: $nbig"
  [ "${nbig:-0}" -gt 0 ] || { echo "FAIL: $gld lacks pe-bigobj-x86-64 support"; return 1; }
  for t in ar ranlib nm objdump objcopy strip dlltool; do
    llvm="$(command -v "llvm-$t" || true)"
    if [ -n "$llvm" ]; then
      printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$llvm" > "$BIN/$T-$t"
    else
      echo "WARNING: llvm-$t not found; $T-$t will fail if used"
      printf '#!/usr/bin/env bash\necho "llvm-%s not available" >&2; exit 1\n' "$t" > "$BIN/$T-$t"
    fi
  done
  printf '#!/usr/bin/env bash\nexec %q cc -target x86_64-windows-gnu -E -xc -DRC_INVOKED "$@"\n' "$ZIG" > "$BIN/zigcpp-rc"
  chmod +x "$BIN/zigcpp-rc"
  local gwr=""
  for c in "$cp_/bin/$T-windres" "$cp_/$T/bin/windres" "/usr/bin/$T-windres"; do
    [ -x "$c" ] || continue
    case "$(readlink -f "$c")" in "$(readlink -f "$BIN")"/*) continue ;; esac
    gwr="$c"; break
  done
  [ -n "$gwr" ] || { echo "FAIL: no GNU mingw windres found (tried \$CONDA_PREFIX/bin/$T-windres, \$CONDA_PREFIX/$T/bin/windres, /usr/bin/$T-windres)"; return 1; }
  echo "GNU windres chosen: $gwr"
  { printf '#!/usr/bin/env bash\nWR=%q\nWORK=%q\nRCPP=%q\n' "$gwr" "$WORK" "$BIN/zigcpp-rc"
    cat <<'EOF'
args=()
for a in "$@"; do
  case "$a" in
    --preprocessor=*) args+=("--preprocessor=$RCPP") ;;
    --preprocessor-arg=*) ;;
    *) args+=("$a") ;;
  esac
done
cap_file() { # rotate <file> to <file>.1 once it exceeds ZIGWRAP_ARGS_MAX bytes (default 50 MB); never fails
  local s; s="$(stat -c %s "$1" 2>/dev/null || wc -c < "$1" 2>/dev/null)" || return 0
  [ "${s:-0}" -le "${ZIGWRAP_ARGS_MAX:-52428800}" ] || mv -f "$1" "$1.1" 2>/dev/null
  return 0
}
{ mkdir -p "$WORK/logs" \
  && cap_file "$WORK/logs/zigwrap.args" \
  && { printf '%s %s mode=windres ORIG: ' "$(date +%T.%N)" "$(basename "$0")"
       printf '%q ' "$@"; printf '\n'
       printf '%s %s mode=windres FINAL: ' "$(date +%T.%N)" "$(basename "$0")"
       printf '%q ' "${args[@]}"; printf '\n'; } >> "$WORK/logs/zigwrap.args"; } 2>/dev/null || true
exec "$WR" "${args[@]}"
EOF
  } > "$BIN/$T-windres"
  chmod +x "$BIN/$T-windres"
  echo "GNU windres version: $("$gwr" --version | head -1)"
  chmod +x "$BIN"/$T-*
}

ph_wrappers() {
  local s wtinc wroot dry sysroot_usr sysroot_re
  wtinc="$WORK/wintool/Library/x86_64-w64-mingw32/sysroot/usr/include"
  [ -f "$wtinc/_mingw.h" ] || { echo "FAIL: wintool sysroot include dir lacks _mingw.h: $wtinc (run phase wintool)"; exit 1; }
  wroot="$WORK/wintool/Library/x86_64-w64-mingw32/sysroot"
  echo "ZIG_MINGW_SYSROOT: $wroot"
  gen_wrappers
  export PATH="$BIN:$PATH"
  # positive check: the mingw driver must use the m2w64 sysroot, not zig's bundled mingw
  printf 'int main(void){return 0;}\n' > "$SMOKE/t.c"
  dry="$(cd "$SMOKE" && ZIG_MINGW_SYSROOT="$wroot" "$MINGW_GCC" -### -c t.c 2>&1)" \
    || { echo "wrapper sanity: FAILED, $MINGW_GCC -### -c t.c exited non-zero:"; printf '%s\n' "$dry" | tail -10; exit 1; }
  sysroot_usr="$wroot/usr"
  sysroot_re="$(printf '%s' "$sysroot_usr" | sed -e 's/[][\\.^$*+?(){}|]/\\&/g')"
  # clang's driver prints --sysroot=<p> as "-isysroot" "<p>" on the cc1 line; accept either form
  grep -Eq -e "--sysroot=$sysroot_re|-isysroot\"?[[:space:]]+\"?$sysroot_re" <<<"$dry" \
    || { echo "wrapper sanity: FAILED, neither --sysroot=$sysroot_usr nor -isysroot $sysroot_usr in the driver's cc1 line:"; printf '%s\n' "$dry" | tail -10; exit 1; }
  case "$dry" in *any-windows-any*)
    echo "wrapper sanity: FAILED, driver uses zig's bundled any-windows-any headers (ZIG_MINGW_SYSROOT ignored)"; exit 1 ;; esac
  echo "wrapper sanity: driver uses sysroot $sysroot_usr"
  {
    echo "mingw C driver: $MINGW_GCC"
    echo "zig: $ZIG ($("$ZIG" version))"
    echo "wine: $WINE"
    echo "bootstrap ghc: $BOOT_GHC ($("$BOOT_GHC" --numeric-version))"
    echo "cabal: $(command -v cabal) ($(cabal --numeric-version))"
    echo "native cc: $NATIVE_CC"
  } | tee "$WORK/buildenv-note"
  for s in chkstk_ms mingw32_stubs iob_compat; do
    "$BIN/$T-gcc" -c "$RECIPE/support/$s.c" -o "$STUBS/$s.o"
    rm -f "$STUBS/lib$s.a"
    "$BIN/$T-ar" rcs "$STUBS/lib$s.a" "$STUBS/$s.o"
  done
  ls -l "$STUBS"
  cd "$SMOKE"
  printf '#include <stdio.h>\nint main(void){printf("hello from wrapper\\n");return 0;}\n' > hello.c
  rm -f hello.exe
  "$BIN/$T-gcc" hello.c -o hello.exe
  [ -f hello.exe ] || { echo "wrapper sanity: FAILED, hello.exe was not produced"; exit 1; }
  pe_check hello.exe || { echo "wrapper sanity: FAILED, hello.exe is not a PE32+ x86-64 executable"; exit 1; }
  echo "wrapper sanity: OK (PE32+ x86-64)"
  if wine_opt_in; then
    echo "wine output (opt-in, non-fatal): $(wine_run ./hello.exe 2>&1 | tail -3 || true)"
  fi
}

# Static libffi from the in-tree tarball (build.sh mingw_build_static_ffi), built with the same zig
# mingw C wrapper the target configure uses and installed in $FFI_INST. Needs phase extract (tarball)
# and phase wrappers (the $BIN wrappers + stub libs).
ph_ffi() {
  local tb bdir="$WORK/_ffi_build" d
  setup_env
  [ -x "$BIN/$T-gcc" ] || { echo "FAIL: $BIN/$T-gcc missing (run phase wrappers)"; exit 1; }
  [ -d "$SRC/libffi-tarballs" ] || { echo "FAIL: $SRC/libffi-tarballs missing (run phase extract)"; exit 1; }
  tb="$(ls "$SRC"/libffi-tarballs/libffi-*.tar.gz 2>/dev/null | head -1 || true)"
  [ -n "$tb" ] || { echo "FAIL: no libffi-*.tar.gz in $SRC/libffi-tarballs"; exit 1; }
  echo "libffi tarball: $tb"
  rm -rf "$bdir" "$FFI_INST"
  mkdir -p "$bdir"
  python -I -c "import sys,tarfile; tarfile.open(sys.argv[1]).extractall(sys.argv[2])" "$tb" "$bdir"
  d="$(find "$bdir" -mindepth 1 -maxdepth 1 -type d -name 'libffi-*' | head -1)"
  [ -n "$d" ] || { echo "FAIL: libffi source dir not found under $bdir"; exit 1; }
  cd "$d"
  ./configure --host="$T" --build="$BUILD_GNU" --disable-shared --enable-static \
    --prefix="$FFI_INST" CC="$BIN/$T-gcc" CFLAGS=-O2 LDFLAGS= CPPFLAGS= \
    AR="$BIN/$T-ar" RANLIB="$BIN/$T-ranlib" NM="$BIN/$T-nm" STRIP="$BIN/$T-strip" \
    OBJDUMP="$BIN/$T-objdump" DLLTOOL="$BIN/$T-dlltool" \
    || { tail -40 config.log; exit 1; }
  make -j"$HJ"
  make install
  [ -f "$FFI_INST/lib/libffi.a" ] || { echo "FAIL: $FFI_INST/lib/libffi.a missing"; exit 1; }
  [ -f "$FFI_INST/include/ffi.h" ] || { echo "FAIL: $FFI_INST/include/ffi.h missing"; exit 1; }
  ls -l "$FFI_INST/lib" "$FFI_INST/include"
}

ph_configure() {
  local args dt=()
  setup_env
  [ -f "$FFI_INST/lib/libffi.a" ] || { echo "FAIL: $FFI_INST/lib/libffi.a missing (run phase ffi)"; exit 1; }
  mkdir -p "$FFI_EMPTY_LIBDIR"
  cd "$SRC"
  # Hadrian does not track wrapper contents/flags, and no later phase wipes _build (only extract
  # re-extracts, and FROM=wrappers/configure does not run it): drop stale objects and configure caches.
  echo "ph_configure: removing stale $SRC/_build, config.cache, autom4te.cache (clean rebuild)"
  rm -rf "$SRC/_build" "$SRC/config.cache" "$SRC/autom4te.cache"
  # Force autoconf cross mode regardless of wine binfmt: conftest executables are never run.
  export cross_compiling=yes
  export CC="$BIN/$T-gcc" CXX="$BIN/$T-g++" CPP="$BIN/$T-gcc -E" LD="$BIN/$T-ld"
  export AR="$BIN/$T-ar" NM="$BIN/$T-nm" RANLIB="$BIN/$T-ranlib" STRIP="$BIN/$T-strip" OBJDUMP="$BIN/$T-objdump"
  export ac_cv_prog_CC="$CC" ac_cv_path_CC="$CC" ac_cv_prog_CXX="$CXX" ac_cv_path_CXX="$CXX"
  export ac_cv_prog_CPP="$CPP" ac_cv_prog_AR="$AR" ac_cv_prog_LD="$LD" ac_cv_prog_NM="$NM"
  export ac_cv_prog_RANLIB="$RANLIB" ac_cv_prog_STRIP="$STRIP" ac_cv_prog_OBJDUMP="$OBJDUMP"
  # windres: configure.ac:481 (distro-toolchain) AC_PATH_PROG([Windres],[windres]) honors a preset
  # $Windres / ac_cv_path_Windres; non-distro path (:484) is AC_CHECK_TARGET_TOOL (prefixed).
  export Windres="$BIN/$T-windres" ac_cv_path_Windres="$BIN/$T-windres" ac_cv_prog_Windres="$BIN/$T-windres"
  export ac_cv_lib_ffi_ffi_call=yes ac_cv_use_system_libffi=yes UseSystemFfi=YES
  local wl="$WINHOST/Library"
  args=(--prefix="$WORK/prefix"
    --build="$BUILD_GNU" --host="$BUILD_GNU" --target="$T"
    --with-intree-gmp=no --with-system-libffi=yes
    --with-curses-includes="$CP/include" --with-curses-libraries="$CP/lib"
    --with-ffi-includes="$FFI_INST/include" --with-ffi-libraries="$FFI_EMPTY_LIBDIR"
    --with-gmp-includes="$wl/include" --with-gmp-libraries="$wl/lib"
    --with-iconv-includes="$wl/include" --with-iconv-libraries="$wl/lib")
  if grep -q -- 'distro-toolchain' configure; then dt=(--enable-distro-toolchain); else
    echo "NOTE: configure has no distro-toolchain option; not passed"; fi
  if ! ./configure "${args[@]}" ${dt[@]+"${dt[@]}"}; then
    if [ "${#dt[@]}" -gt 0 ]; then
      echo "NOTE: configure failed with --enable-distro-toolchain; retrying without it"
      ./configure "${args[@]}" || { tail -60 config.log; exit 1; }
    else
      tail -60 config.log; exit 1
    fi
  fi

  # FP_VISIBILITY_HIDDEN (m4/fp_visibility_hidden.m4) is a plain compile test with no cache variable,
  # so it cannot be preset; comment out the #define in mk/config.h instead (note 17).
  perl -pi -e 's{^[ \t]*#[ \t]*define[ \t]+HAS_VISIBILITY_HIDDEN\b.*$}{/* #undef HAS_VISIBILITY_HIDDEN */}' "$SRC/mk/config.h"
  if grep -qE '^[ \t]*#[ \t]*define[ \t]+HAS_VISIBILITY_HIDDEN' "$SRC/mk/config.h"; then
    echo "ERROR: HAS_VISIBILITY_HIDDEN still defined in mk/config.h"; exit 1
  fi
  echo "HAS_VISIBILITY_HIDDEN disabled in mk/config.h"

  # --- system.config edits (cross lane + target-related mingw_system_config ones)
  local sc="$SRC/hadrian/cfg/system.config"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v autoreconf)" > "$SRC/autoreconf.sh"
  chmod +x "$SRC/autoreconf.sh"
  AR_SH="$SRC/autoreconf.sh" perl -pi -e 's#^(autoreconf[ \t]*=).*#$1 $ENV{AR_SH}#' "$sc"
  sc_prepend conf-cc-args-stage0 "-I$CP/include"
  sc_set conf-gcc-linker-args-stage0 "-Wl,-L$CP/lib -Wl,-rpath,$CP/lib"
  sc_set conf-ld-linker-args-stage0 "-L$CP/lib -rpath $CP/lib"
  perl -pi -e 's#\$\$topdir/bin/touchy\.exe#touch#' "$sc"
  sc_set intree-gmp NO
  sc_set use-system-ffi YES
  sc_set use-system-mingw YES
  sc_set windows-toolchain-autoconf NO
  # ffi-lib-dir is NOT stage-gated in hadrian (Packages.hs ghci/rts --extra-lib-dirs), so it
  # must not hold the win libffi.a or the linux stage0 links pick it. Win-64 links get
  # $FFI_INST/lib via the stage1/stage2 ghc.link.opts in HADRIAN_XSETTINGS instead.
  sc_set ffi-include-dir "$FFI_INST/include"; sc_set ffi-lib-dir "$FFI_EMPTY_LIBDIR"
  sc_set gmp-include-dir "$wl/include"; sc_set gmp-lib-dir "$wl/lib"
  sc_set iconv-include-dir "$wl/include"; sc_set iconv-lib-dir "$wl/lib"
  WR="$BIN/$T-windres" perl -pi -e 's#^((?:settings-windres-command|windres)[ \t]*=[ \t]*).*#$1$ENV{WR}#' "$sc"
  # placeholder mingw trees (as mingw_system_config / mingw_install do)
  local d
  for d in include lib bin share; do
    mkdir -p "$SRC/inplace/mingw/$d"; : > "$SRC/inplace/mingw/$d/__placeholder__"
  done
  grep -n -i -E 'windres|intree-gmp|use-system|touch|stage0|ffi|gmp|iconv' "$sc" || true
}

patch_generate_hs() { # idempotent; fails loudly if the anchor is missing
  local f="$SRC/hadrian/src/Rules/Generate.hs"
  [ -f "$f" ] || { echo "missing $f"; exit 1; }
  python -I - "$f" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
if "-- win-cross: stage0 native config" in s:
    print("Generate.hs already patched")
    sys.exit(0)
old = "    configHContents  <- expr $ map undefinePackage <$> readFileLines configH\n"
new = (
    "    -- win-cross: stage0 native config\n"
    "    stg <- getStage\n"
    "    useS0 <- expr $ if stg == Stage0 then doesFileExist \"mk/config.stage0.h\" else return False\n"
    "    let cfgFile = if useS0 then \"mk/config.stage0.h\" else configH\n"
    "    expr $ need [cfgFile]\n"
    "    configHContents  <- expr $ map undefinePackage <$> readFileLines cfgFile\n"
)
if s.count(old) != 1:
    print("ANCHOR NOT FOUND (count=%d) in %s" % (s.count(old), p))
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
print("Generate.hs patched")
PY
}

patch_deriveconstants_hs() { # idempotent; fails loudly if an anchor is missing
  local g="$SRC/hadrian/src/Rules/Generate.hs"
  local d="$SRC/hadrian/src/Settings/Builders/DeriveConstants.hs"
  [ -f "$g" ] || { echo "missing $g"; exit 1; }
  [ -f "$d" ] || { echo "missing $d"; exit 1; }
  python -I - "$g" "$d" <<'PY'
import sys
M = "-- win-cross: deriveConstants target headers"
edits = [
    (sys.argv[1],
     "                need\n"
     "                    [ prefix -/- \"ghcplatform.h\"\n"
     "                    , prefix -/- \"ghcautoconf.h\"\n"
     "                    , prefix -/- \"ghcversion.h\"\n"
     "                    ]\n",
     "                " + M + "\n"
     "                let hpfx = root -/- stageString (if stage == Stage0 then Stage1 else stage) -/- \"lib\"\n"
     "                need\n"
     "                    [ hpfx -/- \"ghcplatform.h\"\n"
     "                    , hpfx -/- \"ghcautoconf.h\"\n"
     "                    , hpfx -/- \"ghcversion.h\"\n"
     "                    ]\n"),
    (sys.argv[2],
     "    libPath <- expr $ stageLibPath stage\n",
     "    libPath <- expr $ stageLibPath (if stage == Stage0 then Stage1 else stage)  " + M + "\n"),
]
for p, old, new in edits:
    s = open(p).read()
    if M in s:
        print("%s already patched" % p)
        continue
    if s.count(old) != 1:
        print("ANCHOR NOT FOUND (count=%d) in %s" % (s.count(old), p))
        sys.exit(1)
    open(p, "w").write(s.replace(old, new))
    print("%s patched" % p)
PY
}

patch_default_hs() { # idempotent; fails loudly if an anchor is not found exactly once
  local f="$SRC/hadrian/src/Settings/Default.hs"
  [ -f "$f" ] || { echo "missing $f"; exit 1; }
  python -I - "$f" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
M = "-- win-cross: target-os package selection"
if M in s:
    print("Default.hs already patched")
    sys.exit(0)
edits = [
    ("import Oracles.Flag\n",
     "import Oracles.Flag\nimport Oracles.Setting (anyTargetOs)  " + M + "\n"),
    ("    libraries0 <- filter isLibrary <$> stage0Packages\n"
     "    cross      <- flag CrossCompiling\n",
     "    libraries0 <- filter isLibrary <$> stage0Packages\n"
     "    cross      <- flag CrossCompiling\n"
     "    tgtWin     <- anyTargetOs [\"mingw32\"]  " + M + "\n"),
    ("          ++ [ unix     | not windowsHost            ]\n"
     "          ++ [ win32    | windowsHost                ]\n",
     "          ++ [ unix     | not tgtWin                 ]\n"
     "          ++ [ win32    | tgtWin                     ]\n"),
]
for old, new in edits:
    if s.count(old) != 1:
        print("ANCHOR NOT FOUND (count=%d) in %s: %r" % (s.count(old), p, old[:50]))
        sys.exit(1)
    s = s.replace(old, new)
open(p, "w").write(s)
print("Default.hs patched")
PY
}

patch_rtsways_hs() { # WIN_RTS_PROF=0 (default): drop the 4 profiling rts ways from defaultRtsWays (stage1+; stage0 never had them); idempotent
  local f="$SRC/hadrian/src/Settings/Default.hs"
  [ "${WIN_RTS_PROF:-0}" = 1 ] && return 0
  [ -f "$f" ] || { echo "missing $f"; exit 1; }
  python -I - "$f" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = ("      [ profiling, threadedProfiling, debugProfiling, threadedDebugProfiling\n"
       "      , logging, threadedLogging\n")
new = "      [ logging, threadedLogging  -- win-cross: no profiling rts ways\n"
if new in s:
    print("Default.hs rts ways already trimmed")
    sys.exit(0)
if s.count(old) != 1:
    print("ANCHOR NOT FOUND (count=%d) in %s: %r" % (s.count(old), p, old[:50]))
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
print("Default.hs rts ways trimmed (no profiling)")
PY
}

patch_exe_ext_hs() { # idempotent; fails loudly if an anchor is not found exactly once
  local pk="$SRC/hadrian/src/Packages.hs" pr="$SRC/hadrian/src/Rules/Program.hs"
  [ -f "$pk" ] || { echo "missing $pk"; exit 1; }
  [ -f "$pr" ] || { echo "missing $pr"; exit 1; }
  python -I - "$pk" "$pr" <<'PY'
import sys
M = "-- win-cross: target exe extension"
edits = [
    (sys.argv[1],
     [("    return $ path -/- name <.> exe\n",
       "    tgtWin <- anyTargetOs [\"mingw32\"]  " + M + "\n"
       "    let ext = if stage >= Stage1 && tgtWin then \"exe\" else exe\n"
       "    return $ path -/- name <.> ext\n")]),
    (sys.argv[2],
     [("import Oracles.Setting (topDirectory)\n",
       "import Oracles.Setting (topDirectory, anyTargetOs)  " + M + "\n"),
      ("      return (name <.> exe, ctx)\n",
       "      tgtWin <- anyTargetOs [\"mingw32\"]  " + M + "\n"
       "      return (name <.> (if stage >= Stage1 && tgtWin then \"exe\" else exe), ctx)\n")]),
]
for p, es in edits:
    s = open(p).read()
    if M in s:
        print("%s already patched" % p)
        continue
    for old, new in es:
        if s.count(old) != 1:
            print("ANCHOR NOT FOUND (count=%d) in %s: %r" % (s.count(old), p, old[:50]))
            sys.exit(1)
        s = s.replace(old, new)
    open(p, "w").write(s)
    print("%s patched" % p)
PY
}

patch_bindist_hs() { # no_profiled_libs only (build.sh mingw_hadrian): binary-dist wants ghc-iserv-prof, which needs profiled libs; idempotent, fails loudly if the anchor is missing
  local f="$SRC/hadrian/src/Rules/BinaryDist.hs"
  case "$GHC_FLAVOUR" in *no_profiled_libs*) ;; *) return 0 ;; esac
  [ -f "$f" ] || { echo "missing $f"; exit 1; }
  if ! grep -qF 'w <- [vanilla, dynamic]' "$f"; then
    grep -qF 'w <- [vanilla, profiling, dynamic]' "$f" \
      || { echo "ERROR: iservBins ways line not found in $f"; exit 1; }
    perl -pi -e 's#\Qw <- [vanilla, profiling, dynamic]\E#w <- [vanilla, dynamic]#' "$f"
  fi
  grep -qF 'w <- [vanilla, dynamic]' "$f" || { echo "ERROR: failed to edit $f"; exit 1; }
  echo "BinaryDist.hs: iservBins ways without profiling"
}

patch_flag_hs_sharedlibs() { # idempotent; fails loudly if the anchor is not found exactly once
  # target-platform-full is x86_64-w64-mingw32 in the cross config, which hadrian's shared-libs
  # exclusion list misses; without this the perf flavour asks for rts .dll ways.
  local f="$SRC/hadrian/src/Oracles/Flag.hs"
  [ -f "$f" ] || { echo "missing $f"; exit 1; }
  python -I - "$f" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
if '"x86_64-w64-mingw32"' in s:
    print("Flag.hs already patched")
    sys.exit(0)
old = '                                       , "x86_64-unknown-mingw32"\n'
new = old + '                                       , "x86_64-w64-mingw32"\n'
if s.count(old) != 1:
    print("ANCHOR NOT FOUND (count=%d) in %s: %r" % (s.count(old), p, old.strip()))
    sys.exit(1)
open(p, "w").write(s.replace(old, new))
print("Flag.hs: platformSupportsSharedLibs excludes x86_64-w64-mingw32")
PY
}

fix_backslash_includes() { # idempotent; rewrites only #include lines; prints changed files
  local d dirs=() files f
  for d in rts includes libraries compiler utils; do [ -d "$SRC/$d" ] && dirs+=("$SRC/$d"); done
  files="$(grep -rlE --include='*.c' --include='*.h' --include='*.cmm' --include='*.hsc' --include='*.hs' --include='*.S' \
    '^\s*#\s*include\s*[<"][^">]*\\' "${dirs[@]}" 2>/dev/null || true)"
  [ -n "$files" ] || { echo "fix_backslash_includes: nothing to change"; return 0; }
  while IFS= read -r f; do
    perl -pi -e 'if (/^\s*#\s*include/) { s{^(\s*#\s*include\s*[<"])([^">]*)}{ my ($a,$b)=($1,$2); $b =~ tr{\\}{/}; "$a$b" }e }' "$f"
    echo "fix_backslash_includes: rewrote $f"
  done <<< "$files"
}

fix_include_case() { # idempotent; lowercases #include names that exist only in lowercase in zig's mingw headers; prints changed files
  local zdir="" d
  [ -n "$ZIG" ] && zdir="$(dirname "$ZIG")/../lib/zig/libc/include/any-windows-any"
  if [ ! -d "$zdir" ]; then
    for d in "${CONDA_PREFIX:-/nonexistent}"/lib/zig/libc/include/any-windows-any; do [ -d "$d" ] && zdir="$d" && break; done
  fi
  [ -d "$zdir" ] || { echo "fix_include_case: zig mingw include dir not found"; return 1; }
  python3 -I - "$zdir" "$SRC" <<'PY'
import os, re, sys
zdir, src = sys.argv[1], sys.argv[2]
have = set()
for root, _, fs in os.walk(zdir):
    for n in fs:
        have.add(os.path.relpath(os.path.join(root, n), zdir).replace(os.sep, "/"))
local_names = set()  # lowercased basenames of every file in the GHC tree (any case)
for top in ("rts", "includes", "libraries", "_build/stage1/lib", "_build/stage1/rts"):
    for _r, _, fs in os.walk(os.path.join(src, top)):
        for n in fs:
            local_names.add(n.lower())
exts = (".c", ".h", ".hsc", ".cmm", ".hs", ".S")
pat = re.compile(r'^(\s*#\s*include\s*)<([^">]*)(>)')
for top in ("rts", "includes", "libraries"):
    for root, _, fs in os.walk(os.path.join(src, top)):
        for n in fs:
            if not n.endswith(exts):
                continue
            p = os.path.join(root, n)
            try:
                lines = open(p, encoding="latin-1", newline="").read().splitlines(True)
            except OSError:
                continue
            changed = False
            for i, ln in enumerate(lines):
                m = pat.match(ln)
                if not m:
                    continue
                x = m.group(2)
                low = x.lower()
                if low == x or x in have or low not in have or os.path.exists(os.path.join(root, x)):
                    continue
                if os.path.basename(low) in local_names:  # GHC-local header (any case): never touch
                    continue
                lines[i] = m.group(1) + "<" + low + m.group(3) + ln[m.end():]
                changed = True
            if changed:
                open(p, "w", encoding="latin-1", newline="").write("".join(lines))
                print("fix_include_case: rewrote %s" % p)
PY
}

fix_windows_host_detection() { # idempotent; adds |*windows* to mingw case patterns in library configure(.ac); prints changed lines
  local f
  for f in "$SRC"/libraries/*/configure "$SRC"/libraries/*/configure.ac \
           "$SRC"/libraries/*/*/configure "$SRC"/libraries/*/*/configure.ac; do
    [ -f "$f" ] || continue
    case "$f" in */cabal-testsuite/*) continue;; esac
    if grep -qE '^[[:space:]]*[-*|[:alnum:]_.]*\*(-)?mingw(32|64)?\*[-*|[:alnum:]_.]*\)' "$f" 2>/dev/null \
       && ! grep -qE '^[[:space:]]*[-*|[:alnum:]_.]*\*(-)?mingw(32|64)?\*[-*|[:alnum:]_.]*\*windows\*[-*|[:alnum:]_.]*\)' "$f"; then
      perl -pi -e 'if (/^\s*[-*|\w.]*\*-?mingw(?:32|64)?\*[-*|\w.]*\)/ && !/\*windows\*/) { s/\)/|*windows*)/ }' "$f"
      echo "fix_windows_host_detection: patched $f"
      grep -nE '\*windows\*' "$f" | sed 's/^/  /'
    fi
  done
}

stage1_lib_rels() { # real hadrian package paths (e.g. libraries/containers/containers) that have a stage1 build dir
  local c r
  while IFS= read -r c; do
    r="$(dirname "${c#"$SRC/"}")"
    [ "$(basename "$r")" = "$(basename "$c" .cabal)" ] || continue
    [ -d "$SRC/_build/stage1/$r" ] && echo "$r"
  done < <(find "$SRC/libraries" -mindepth 2 -maxdepth 3 -name '*.cabal' | sort)
  return 0
}

clean_failed_lib_configure() { # reset configure state only for stage1 libs whose configure failed (no libHS*.a and config.log has 'configure: error'; keeps ghc-prim, ghc-bignum)
  local d n r
  for r in $(stage1_lib_rels); do
    d="$SRC/_build/stage1/$r/"
    n="$(basename "$r")"
    case "$n" in ghc-prim|ghc-bignum) continue;; esac
    if ! ls "$d"build/libHS*.a >/dev/null 2>&1 && grep -q 'configure: error' "$d"build/config.log 2>/dev/null; then
      if [ -f "$d/build/config.log" ]; then
        mkdir -p "$LOGS"
        cp "$d/build/config.log" "$LOGS/config-$n-stage1.log"
        echo "clean_failed_lib_configure: saved config.log for $n to $LOGS/config-$n-stage1.log"
      fi
      rm -f "$d/setup-config" "$d/build/config.status" "$d/build/config.log"
      echo "clean_failed_lib_configure: reset $n"
    fi
  done
}

patch_pei386_nested() { # idempotent; fails loudly if an anchor is not found exactly once
  local f="$SRC/rts/linker/PEi386.c"
  [ -f "$f" ] || { echo "missing $f"; exit 1; }
  python -I - "$f" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
M = "/* win-cross: hoisted nested comp for clang */"
if M in s:
    print("PEi386.c already patched")
    sys.exit(0)
td_old = "      typedef struct _SymX { SymbolName* name; uintptr_t loc; } SymX;\n"
comp_old = (
    "      int comp (const void * elem1, const void * elem2)\n"
    "      {\n"
    "          SymX f = *((SymX*)elem1);\n"
    "          SymX s = *((SymX*)elem2);\n"
    "          if (f.loc > s.loc) return  1;\n"
    "          if (f.loc < s.loc) return -1;\n"
    "          return 0;\n"
    "      }\n"
)
qs_old = "      qsort (locs, obj->n_symbols, sizeof (SymX), comp);\n"
qs_new = "      qsort (locs, obj->n_symbols, sizeof (SymX), pei386_symx_comp);\n"
fn_old = (
    "pathchar*\n"
    "resolveSymbolAddr_PEi386 (pathchar* buffer, int size,\n"
)
hoist = (
    M + "\n"
    "typedef struct _SymX { SymbolName* name; uintptr_t loc; } SymX;\n"
    "\n"
    "static int pei386_symx_comp (const void * elem1, const void * elem2)\n"
    "{\n"
    "    SymX f = *((SymX*)elem1);\n"
    "    SymX s = *((SymX*)elem2);\n"
    "    if (f.loc > s.loc) return  1;\n"
    "    if (f.loc < s.loc) return -1;\n"
    "    return 0;\n"
    "}\n"
    "\n"
)
for name, a in (("typedef", td_old), ("comp", comp_old), ("qsort", qs_old), ("function", fn_old)):
    if s.count(a) != 1:
        print("ANCHOR NOT FOUND (%s, count=%d) in %s" % (name, s.count(a), p))
        sys.exit(1)
s = s.replace(td_old, "").replace(comp_old, "").replace(qs_old, qs_new)
s = s.replace(fn_old, hoist + fn_old)
open(p, "w").write(s)
print("PEi386.c patched")
PY
}

scan_nested_functions() { # heuristic, never fails; prints file:line of candidate nested C function definitions
  local d dirs=()
  for d in rts/win32 rts/linker; do [ -d "$SRC/$d" ] && dirs+=("$SRC/$d"); done
  echo "scan_nested_functions: candidates (heuristic)"
  find "${dirs[@]}" -name '*.c' 2>/dev/null | sort | while IFS= read -r f; do
    awk -v F="$f" '
      /^[ ]{2,}[A-Za-z_][A-Za-z0-9_ \*]*[ \*][A-Za-z_][A-Za-z0-9_]*[ ]*\(.*\)[ ]*$/ || /^\t+[A-Za-z_][A-Za-z0-9_ \*]*[ \*][A-Za-z_][A-Za-z0-9_]*[ ]*\(.*\)[ ]*$/ { cand = $0; cl = NR; next }
      /^[ \t]*\{[ \t]*$/ { if (cl == NR - 1 && cand !~ /^[ \t]*(if|for|while|switch|else|return|do|sizeof)[ (]/) print F ":" cl ": " cand }
      { cl = 0 }
    ' "$f"
  done || true
  return 0
}

ph_nativecfg() {
  local nsrc="$WORK/native-src/ghc-9.2.8" h
  setup_env
  rm -rf "$WORK/native-src"; mkdir -p "$WORK/native-src"
  tar -xJf "$DL/ghc-9.2.8-src.tar.xz" -C "$WORK/native-src"
  [ -d "$nsrc" ] || { echo "native extract failed: $nsrc missing"; exit 1; }
  cd "$nsrc"
  export CC="$NATIVE_CC" CXX="${NATIVE_CXX:-$NATIVE_CC}"
  # native configure: no --target/--host/--build
  ./configure --prefix="$WORK/native-prefix" --with-intree-gmp=no \
    --with-gmp-includes="$CP/include" --with-gmp-libraries="$CP/lib" \
    --with-curses-includes="$CP/include" --with-curses-libraries="$CP/lib" \
    || { tail -60 config.log; exit 1; }
  h="$nsrc/mk/config.h"
  [ -f "$h" ] || { echo "native configure produced no mk/config.h"; exit 1; }
  cp "$h" "$SRC/mk/config.stage0.h"
  grep -E '^#define SIZEOF_LONG ' "$SRC/mk/config.stage0.h" || true
  grep -qE '^#define SIZEOF_LONG 8$' "$SRC/mk/config.stage0.h" || { echo "sanity: SIZEOF_LONG is not 8"; exit 1; }
  if grep -E 'HAVE_WINDOWS_H' "$SRC/mk/config.stage0.h"; then
    grep -qE '^#define HAVE_WINDOWS_H' "$SRC/mk/config.stage0.h" && { echo "sanity: HAVE_WINDOWS_H defined in native config"; exit 1; }
  fi
  patch_generate_hs
  patch_deriveconstants_hs
}

ph_hadrian() {
  local out
  setup_env; gen_wrappers
  [ -f "$SRC/mk/config.stage0.h" ] || cp "$WORK/native-src/ghc-9.2.8/mk/config.h" "$SRC/mk/config.stage0.h" \
    || { echo "mk/config.stage0.h missing; run phase nativecfg"; exit 1; }
  patch_generate_hs
  patch_deriveconstants_hs
  patch_default_hs
  patch_rtsways_hs
  patch_exe_ext_hs
  patch_bindist_hs
  patch_flag_hs_sharedlibs
  fix_backslash_includes
  fix_include_case
  fix_windows_host_detection
  patch_pei386_nested
  scan_nested_functions
  "$CABAL" user-config init || true
  "$CABAL" v2-update
  cd "$SRC/hadrian"
  # conda-forge ghc 9.2.8 hsc2hs wrapper is broken (glues --cflag/--lflag into one arg);
  # hadrian itself builds its own stage0 hsc2hs, so only this cabal build needs the fix.
  mkdir -p "$WORK/bootbin"
  printf '#!/bin/sh\nexec "%s/lib/ghc-9.2.8/bin/hsc2hs-ghc-9.2.8" --template="%s/lib/ghc-9.2.8/lib/template-hsc.h" "$@" -I"%s/include/"\n' \
    "$CP" "$CP" "$CP" > "$WORK/bootbin/hsc2hs"
  chmod +x "$WORK/bootbin/hsc2hs"
  "$CABAL" v2-build -j"$HJ" --with-ghc="$BOOT_GHC" --with-gcc="$NATIVE_CC" \
    --with-hsc2hs="$WORK/bootbin/hsc2hs" \
    --with-ar="$NATIVE_AR" --with-ld="$NATIVE_LD" \
    --ghc-options="-optl-L$CP/lib -optl-Wl,-rpath,$CP/lib" hadrian
  out="$(find "$SRC/hadrian/dist-newstyle/build" -name hadrian -type f | head -1)"
  [ -x "$out" ] || { echo "hadrian binary not found"; exit 1; }
  echo "$out" > "$STAMPS/hadrian.path"
  echo "hadrian: $out"
}

smoke_stage1() {
  local g opt res=FAIL
  g="$(find "$SRC/_build/stage0/bin" -maxdepth 1 -type f -name '*ghc' 2>/dev/null | head -1)"
  if [ -z "$g" ]; then echo "stage1 smoke: no cross ghc found in _build/stage0/bin"
  else
    echo "stage1 cross ghc: $g"
    cd "$SMOKE"
    printf 'main :: IO ()\nmain = putStrLn "hello from stage1"\n' > hello.hs
    for opt in "" "-B$SRC/_build/stage1/lib"; do
      rm -f hello_hs.exe
      # shellcheck disable=SC2086
      if "$g" $opt -optl-L"$FFI_INST/lib" hello.hs -o hello_hs.exe && pe_check hello_hs.exe; then
        res=PASS; break
      fi
    done
    if wine_opt_in && [ -f hello_hs.exe ]; then
      echo "stage1 hello.exe under wine (opt-in, non-fatal): $(wine_run ./hello_hs.exe 2>&1 | tail -1 || true)"
    fi
  fi
  echo "$res" > "$STAMPS/stage1.smoke"
  echo "stage1 hello.exe PE32+ x86-64 check: $res"
}

ph_stage1() {
  local attempt ok=0
  rm -f "$STAMPS/stage1.smoke"
  strip_winhost_ffi_libs
  setup_env; gen_wrappers; load_hadrian; cd "$SRC"
  patch_default_hs
  patch_exe_ext_hs
  fix_backslash_includes
  fix_include_case
  fix_windows_host_detection
  clean_failed_lib_configure
  patch_pei386_nested
  scan_nested_functions
  rm -f "$SRC/_build/stage0/lib/ghcautoconf.h"
  rm -f "$SRC/_build/stage0/lib/DerivedConstants.h"
  rm -rf "$SRC/_build/stage1/rts/setup-config"
  hrun rts-headers _build/stage1/lib/DerivedConstants.h _build/stage1/lib/ghcautoconf.h _build/stage1/lib/ghcplatform.h
  hrun stage1-exe stage1:exe:ghc-bin
  for attempt in 1 2 3; do
    if hrun "stage1-lib-$attempt" stage1:lib:ghc; then ok=1; break; fi
    recache "$SRC/_build/stage1/lib/package.conf.d"
  done
  [ "$ok" = 1 ] || { echo "stage1:lib:ghc failed 3 times"; exit 1; }
  smoke_stage1 || true
}

# Optional quick check (not in PHASES): ONLY=libcfg. Verifies stage1 lib configures ran in cross mode.
ph_libcfg() {
  setup_env; load_hadrian; cd "$SRC"
  local pkg cfg bad=0 why
  for pkg in base directory ghc-bignum process time; do
    hrun "libcfg-$pkg" "_build/stage1/libraries/$pkg/setup-config"
  done
  for pkg in base directory ghc-bignum process time; do
    cfg="$SRC/_build/stage1/libraries/$pkg/build/config.log"
    why=""
    if [ ! -f "$cfg" ]; then
      why="no config.log"
    elif grep -qE 'conftest(\.exe)?: cannot execute|\./conftest' "$cfg"; then
      why="conftest.exe was executed"
    elif ! grep -qE "checking whether we are cross compiling\.\.\. yes|build_alias='${BUILD_GNU}'" "$cfg"; then
      why="not cross compiling (no 'cross compiling... yes', no build_alias)"
    fi
    if [ -n "$why" ]; then echo "libcfg $pkg: FAIL ($why)"; bad=1; else echo "libcfg $pkg: PASS"; fi
  done
  [ "$bad" = 0 ]
}

ph_stage2libs() {
  echo "skipped: cross build uses stage1 target libraries"
}

ph_stage2exe() {
  local g res=FAIL out rc=n/a
  strip_winhost_ffi_libs
  setup_env; load_hadrian; cd "$SRC"
  hrun stage2-ghc-bin stage2:exe:ghc-bin --freeze1
  g="$SRC/_build/stage1/bin/$T-ghc.exe"
  [ -f "$g" ] || g="$(find "$SRC/_build/stage1/bin" -maxdepth 1 -type f -name '*ghc.exe' ! -name '*pkg*' 2>/dev/null | head -1)"
  if [ -z "$g" ]; then echo "no Windows ghc.exe found under _build/stage1/bin"
  else
    echo "windows ghc: $g"
    pe_check "$g" && res=PASS
    if wine_opt_in; then
      rc=0
      out="$(WINE_DBG="${SMOKE_WINEDEBUG:-err+all,fixme-all}" wine_run "$g" --version 2>&1)" || rc=$?
      printf '%s\n' "$out"
      echo "wine ghc.exe --version exit=$rc (opt-in, non-fatal)"
    fi
  fi
  assert_no_ffi_dll_imports "$SRC/_build/stage1/bin" "$SRC/_build/stage1/lib/bin"
  echo "$res" > "$STAMPS/stage2exe.wine"
  echo "stage2 ghc.exe PE32+ x86-64 check: $res (wine exit=$rc)"
}

# assert_no_ffi_dll_imports <dir>...: every *.exe/*.dll in the dirs (missing dirs skipped, ffi-8.dll itself
# ignored) must have an objdump import table without any ffi DLL. If IMPORTS_STAMP is set, the result line
# is also written there.
assert_no_ffi_dll_imports() {
  local d f n=0 dlls msg
  for d in "$@"; do
    [ -d "$d" ] || continue
    for f in "$d"/*.exe "$d"/*.dll; do
      [ -f "$f" ] || continue
      case "$(basename "$f" | tr 'A-Z' 'a-z')" in ffi-8.dll) continue ;; esac
      dlls="$("$BIN/$T-objdump" -p "$f" 2>/dev/null | grep 'DLL Name:' || true)"
      if [ -z "$dlls" ]; then
        echo "FAIL: $f: objdump -p printed no 'DLL Name:' lines (inspector broken?)"; exit 1
      fi
      if grep -qi 'DLL Name: .*ffi' <<< "$dlls"; then
        echo "FAIL: $f imports $(grep -i 'DLL Name: .*ffi' <<< "$dlls" | head -1 | sed 's/.*DLL Name: *//')"; exit 1
      fi
      n=$((n + 1))
    done
  done
  msg="imports gate: $n files, no ffi DLL"
  echo "$msg"
  [ -z "${IMPORTS_STAMP:-}" ] || echo "$msg" > "$IMPORTS_STAMP"
}

ph_bindist() {
  local d n r c rt=()
  setup_env; load_hadrian; cd "$SRC"
  for d in include lib bin share; do
    mkdir -p "$SRC/_build/mingw/$d"
    echo "provided by the zig toolchain" > "$SRC/_build/mingw/$d/__placeholder__"
  done
  # repair: libs that lost setup-config get their whole stage1 dir (and registered conf) removed, then are rebuilt from scratch
  for r in $(stage1_lib_rels); do
    n="$(basename "$r")"
    case "$n" in ghc-prim|ghc-bignum) continue;; esac
    if [ ! -f "$SRC/_build/stage1/$r/setup-config" ]; then
      rm -rf "$SRC/_build/stage1/$r"
      echo "bindist: removed _build/stage1/$r (no setup-config)"
      for c in "$SRC/_build/stage1/lib/package.conf.d/$n"-*.conf; do
        [ -e "$c" ] || continue
        rm -f "$c"
        echo "bindist: removed $c"
      done
      rt+=("stage1:lib:$n")
    fi
  done
  if [ "${#rt[@]}" -gt 0 ]; then
    echo "bindist: rebuilding libs without setup-config: ${rt[*]}"
    hrun bindist-relib "${rt[@]}" --freeze1
    recache "$SRC/_build/stage1/lib/package.conf.d"
  fi
  # recipe cross lane (build.sh:650): binary-dist --prefix --freeze1 --freeze2 (-dir: no tarball)
  hrun binary-dist-dir binary-dist-dir --prefix="$WORK/prefix" --freeze1 --freeze2
  d="$(find "$SRC/_build/bindist" -maxdepth 1 -type d -name 'ghc-9.2.8-*' | head -1)"
  [ -n "$d" ] || { echo "no bindist dir produced"; exit 1; }
  echo "$d" > "$STAMPS/bindist.dir"
  echo "bindist dir: $d"
  du -sh "$d"
}

# ---------------------------------------------------------------- wintool / package
# wintool: the conda-forge m2w64 gcc toolchain the installed Windows ghc.exe calls at run time.
# Mirrors the native win-64 recipe: run dep "gcc_win-64 >=15" (recipe.yaml:149, which brings
# gcc_impl_win-64 + binutils_impl_win-64), build deps libgcc-devel_win-64 (recipe.yaml:88) and
# stdlib m2w64_c = m2w64-sysroot 12 (.ci_support/win_64_.yaml:21-24).
WINTOOL="$WORK/wintool"

find_wintool_bin() {
  local g
  g="$(find "$WINTOOL" -name 'x86_64-w64-mingw32-gcc.exe' 2>/dev/null | head -1)"
  [ -n "$g" ] && dirname "$g"
  return 0
}

ph_wintool() {
  local b
  b="$(find_wintool_bin)"
  if [ -n "$b" ]; then
    echo "wintool env already present: $WINTOOL"
  else
    rm -rf "$WINTOOL"
    micromamba create -y -r "$WORK/mamba-root" -p "$WINTOOL" --platform win-64 \
      -c conda-forge --override-channels \
      "gcc_win-64>=15" "binutils_impl_win-64" "libgcc-devel_win-64" \
      "m2w64-sysroot_win-64=12" libiconv
    b="$(find_wintool_bin)"
  fi
  [ -n "$b" ] || { echo "x86_64-w64-mingw32-gcc.exe not found under $WINTOOL"; exit 1; }
  echo "x86_64-w64-mingw32-gcc.exe is in: $b"
  echo "$b" > "$STAMPS/wintool.bin"
  ls "$b" | head -40
}

wpath() { printf 'Z:%s' "${1//\//\\}"; }

# set_setting <file> <key> <value> <set|pre|app>; verified, exit 1 on miss
set_setting() {
  local f="$1" k="$2" v="$3" m="$4" line pat
  K="$k" V="$v" M="$m" perl -pi -e 'BEGIN{$k=$ENV{K};$v=$ENV{V};$m=$ENV{M}} s#("\Q$k\E",\s*")([^"]*)#$1.($m eq "set" ? $v : $m eq "pre" ? "$v $2" : "$2 $v")#e' "$f"
  grep -qF -- "\"$k\"" "$f" || { echo "settings: key missing: $k"; exit 1; }
  line="$(grep -F -- "\"$k\"" "$f" | head -1)"
  case "$m" in
    set) pat="\"$k\", \"$v\"" ;;
    pre) pat="\"$v " ;;
    *)   pat=" $v\"" ;;
  esac
  case "$m" in
    pre) grep -qF -- "$v " <<< "$line" || { echo "settings: edit not applied: $k ($m)"; exit 1; } ;;
    *)   [[ "$line" == *"$pat"* ]] || { echo "settings: edit not applied: $k ($m)"; exit 1; } ;;
  esac
  echo "settings: $line"
}

pkg_wine() {
  local wp="" d
  for d in "$PKG/bin" "$WINTOOL_BIN" "$WINTOOL/Library/bin" "$WINTOOL/Library/usr/bin" "$WINTOOL/Library/mingw-w64/bin"; do
    [ -d "$d" ] && wp="${wp:+$wp;}$(wpath "$d")"
  done
  env -u LD_LIBRARY_PATH WINEDEBUG=-all WINEPREFIX="$WORK/wineprefix" \
    WINEDLLOVERRIDES="mscoree,mshtml=" WINEPATH="$wp" timeout 900 "$WINE" "$@"
}

# Drop build-time _ffi_inst / _ffi_empty_libdir value tokens from the path-like fields of a conf
# (build.sh mingw_finalize_package_db). Fields stay as "name:" when emptied. <conf>
scrub_ffi_build_paths() {
  perl -0777 -pi -e '
    s{^((?:include-dirs|library-dirs|dynamic-library-dirs|ld-options|extra-ghci-libraries):)(.*?)(?=^\S|\z)}{
      my ($h, $b) = ($1, $2);
      $b =~ s/(?<=\s)"?[^\s"]*(?:_ffi_inst|_ffi_empty_libdir)[^\s"]*"?(?=\s|\z)//g;
      $b =~ s/(\r?\n)[ \t]+(?=\r?\n|\z)//g;
      $h . $b;
    }mesg;' "$1"
}

# The rts conf asks for -lffi, which ld would resolve to a conda import lib: point it at the renamed
# static lib in ${pkgroot}/stubs (build.sh mingw_finalize_package_db). Fails loudly. <conf>
rewrite_rts_ffi_conf() {
  local conf="$1"
  STUBS_ENTRY='${pkgroot}/stubs' perl -0777 -pi -e '
    my $nl = /\r\n/ ? "\r\n" : "\n";
    s{^(extra-libraries:)(.*?)(?=^\S|\z)}{
      my ($h, $b) = ($1, $2);
      $b =~ s/(?<![\w.-])ffi(?![\w.-])/ffi_static/g;
      $h . $b;
    }mesg;
    if (/^library-dirs:/m) {
      s{^(library-dirs:)(.*?)(?=^\S|\z)}{
        my ($h, $b) = ($1, $2);
        if (index($b, $ENV{STUBS_ENTRY}) < 0) {
          $b =~ s/(\s*)\z//;
          $b .= $nl . "    " . $ENV{STUBS_ENTRY} . $1;
        }
        $h . $b;
      }mse;
    } else {
      $_ .= $nl unless /\n\z/;
      $_ .= "library-dirs: " . $ENV{STUBS_ENTRY} . $nl;
    }' "$conf"
  perl -0777 -ne '
    my ($el) = /^extra-libraries:(.*?)(?=^\S|\z)/ms;
    exit 1 unless defined $el && $el =~ /(?<![\w.-])ffi_static(?![\w.-])/ && $el !~ /(?<![\w.-])ffi(?![\w.-])/;
    exit 1 if /_ffi_inst/;
    exit 1 unless /^library-dirs:.*?\$\{pkgroot\}\/stubs/ms;' "$conf" \
    || { echo "FAIL: $conf lacks ffi_static in extra-libraries or stubs in library-dirs, or still references _ffi_inst"; grep -n -B2 _ffi_inst "$conf" >&2; exit 1; }
}

ph_package() {
  local B PKG S dll f e src dst out sfile WINTOOL_BIN k prof
  setup_env
  rm -f "$STAMPS/package.smoke"
  B="$SRC/_build/bindist/ghc-9.2.8-x86_64-w64-mingw32"
  PKG="$WORK/pkg"
  [ -d "$B" ] || { echo "bindist missing: $B"; exit 1; }
  WINTOOL_BIN="$(cat "$STAMPS/wintool.bin" 2>/dev/null || true)"
  [ -n "$WINTOOL_BIN" ] && [ -d "$WINTOOL_BIN" ] || { echo "WINTOOL_BIN missing; run phase wintool"; exit 1; }

  # a. layout
  rm -rf "$PKG"
  mkdir -p "$PKG"/{bin,lib/bin,lib/stubs,lib/winlibs}
  cp -r "$B/lib/." "$PKG/lib/"
  rm -rf "$PKG/lib/configure" "$PKG/lib/Makefile" "$PKG/lib/mk" "$PKG/lib/wrappers"

  # b. rename exes
  for e in "ghc-9.2.8:ghc.exe ghc-9.2.8.exe" "ghc-pkg-9.2.8:ghc-pkg.exe" \
           "hsc2hs-ghc-9.2.8:hsc2hs.exe" "hp2ps-ghc-9.2.8:hp2ps.exe"; do
    src="$B/bin/$T-${e%%:*}.exe"
    [ -f "$src" ] || { echo "missing: $src"; exit 1; }
    for dst in ${e#*:}; do cp "$src" "$PKG/bin/$dst"; done
  done
  src="$B/lib/bin/$T-unlit.exe"
  [ -f "$src" ] || { echo "missing: $src"; exit 1; }
  mv "$PKG/lib/bin/$T-unlit.exe" "$PKG/lib/bin/unlit.exe"

  # c. touchy
  "$BIN/$T-gcc" "$SRC/utils/touchy/touchy.c" -o "$PKG/lib/bin/touchy.exe"
  [ -f "$PKG/lib/bin/touchy.exe" ] || { echo "touchy.exe not built"; exit 1; }

  # d. runtime DLLs (no ffi DLL: libffi is linked statically, see note 30)
  for dll in libgmp-10.dll iconv.dll charset.dll libwinpthread-1.dll libgcc_s_seh-1.dll; do
    if [ -f "$WINHOST/Library/bin/$dll" ]; then
      cp "$WINHOST/Library/bin/$dll" "$PKG/bin/"
      cp "$WINHOST/Library/bin/$dll" "$PKG/lib/bin/"
    else
      echo "WARNING: DLL missing in winhost: $dll"
    fi
  done
  rm -f "$STAMPS/package.imports"
  IMPORTS_STAMP="$STAMPS/package.imports" assert_no_ffi_dll_imports "$PKG/bin" "$PKG/lib/bin"

  # e. stub libs, plus the static libffi (renamed so -lffi_static cannot resolve to a conda ffi import lib)
  for f in iob_compat mingw32_stubs chkstk_ms; do
    cp "$STUBS/lib$f.a" "$PKG/lib/stubs/"
  done
  [ -f "$FFI_INST/lib/libffi.a" ] || { echo "FAIL: $FFI_INST/lib/libffi.a missing"; exit 1; }
  cp "$FFI_INST/lib/libffi.a" "$PKG/lib/stubs/libffi_static.a"
  # (the libffi LICENSE is not shipped: this prototype has no licenses area)

  # f. winlibs + package.conf.d rewrite
  mkdir -p "$PKG/lib/winlibs/lib" "$PKG/lib/winlibs/include"
  for f in "$WINHOST/Library/lib"/*gmp*.lib "$WINHOST/Library/lib"/*gmp*.dll.a "$WINHOST/Library/lib"/*gmp*.a \
           "$WINHOST/Library/lib"/*iconv*.lib "$WINHOST/Library/lib"/*iconv*.dll.a "$WINHOST/Library/lib"/*iconv*.a; do
    [ -e "$f" ] && cp -L "$f" "$PKG/lib/winlibs/lib/"
  done
  for f in gmp.h iconv.h; do
    cp "$WINHOST/Library/include/$f" "$PKG/lib/winlibs/include/"
  done
  # ffi headers come from the static install (the conda ones declare dllimport)
  for f in ffi.h ffitarget.h; do
    cp "$FFI_INST/include/$f" "$PKG/lib/winlibs/include/"
  done
  ls "$PKG/lib/winlibs/lib"
  # package.cache (and its lock) were copied from the bindist and still embed the
  # old build-tree paths; they are stale once the .conf files are rewritten below.
  # Step h (recache) regenerates package.cache, so drop them here.
  rm -f "$PKG/lib/package.conf.d/package.cache" "$PKG/lib/package.conf.d/package.cache.lock"
  for f in "$PKG"/lib/package.conf.d/*.conf; do
    [ -e "$f" ] || continue
    SRCL="$WINHOST/Library/lib" SRCI="$WINHOST/Library/include" \
      perl -pi -e 's#\Q$ENV{SRCL}\E#\${pkgroot}/winlibs/lib#g; s#\Q$ENV{SRCI}\E#\${pkgroot}/winlibs/include#g' "$f"
  done
  # rts conf: ffi -> ffi_static, drop the build-tree _ffi_inst dirs, add ${pkgroot}/stubs (before the
  # build-tree path guard below, so that guard stays meaningful)
  for f in "$PKG"/lib/package.conf.d/*.conf; do
    [ -e "$f" ] || continue
    scrub_ffi_build_paths "$f"
  done
  ls "$PKG"/lib/package.conf.d/rts-*.conf
  for f in "$PKG"/lib/package.conf.d/rts-*.conf; do
    [ -f "$f" ] || { echo "FAIL: no rts conf in $PKG/lib/package.conf.d"; exit 1; }
    rewrite_rts_ffi_conf "$f"
  done
  # rts ways gate: no profiling rts libs (unless WIN_RTS_PROF=1); the 6 non-profiling ways must exist
  if [ "${WIN_RTS_PROF:-0}" != 1 ]; then
    prof="$(find "$PKG/lib" -name 'libHSrts*_p.a' | head -3)"
    [ -z "$prof" ] || { echo "FAIL: profiling rts libs present:"; echo "$prof"; exit 1; }
    for k in "" _thr _l _thr_l _debug _thr_debug; do
      [ -n "$(find "$PKG/lib" -name "libHSrts-1.0.2$k.a" | head -1)" ] \
        || { echo "FAIL: rts way lib libHSrts-1.0.2$k.a missing under $PKG/lib"; exit 1; }
    done
  fi
  if grep -qF -e "$WORK" -e _ffi_inst -e _ffi_empty_libdir "$PKG"/lib/package.conf.d/*.conf; then
    grep -nF -e "$WORK" -e _ffi_inst -e _ffi_empty_libdir "$PKG"/lib/package.conf.d/*.conf
    echo "FAIL: build-time path left in the package db confs (offending file:line:content above)"
    exit 1
  fi
  # Prototype for patching base.cabal extra-libraries msvcrt->ucrt on UCRT targets;
  # see board ghc-windows seq 136/138. Step h (recache) below picks this up.
  basec=("$PKG"/lib/package.conf.d/base-*.conf)
  if [ "${#basec[@]}" -ne 1 ] || [ ! -e "${basec[0]}" ]; then
    echo "FAIL: expected exactly one base-*.conf in package.conf.d, got ${#basec[@]}"
    exit 1
  fi
  perl -0pi -e 's{^extra-libraries:[^\n]*(?:\n[ \t]+[^\n]*)*}{my $b = $&; $b =~ s/\bmsvcrt\b/ucrt/g; $b}gme' "${basec[0]}"
  if ! perl -0ne 'print $& while /^extra-libraries:[^\n]*(?:\n[ \t]+[^\n]*)*/gm' "${basec[0]}" | grep -qw -- ucrt \
     || grep -q -- msvcrt "${basec[0]}"; then
    echo "FAIL: base conf extra-libraries msvcrt->ucrt rewrite did not take effect (${basec[0]})"
    exit 1
  fi
  # The RTS linker in GHCi/TH must not load the static mingw32/ucrt/msvcrt archives (unknown
  # __main/__DTOR_LIST__/.refptr.__stack_chk_guard, then ftruncate64 in HSbase.o). A non-empty
  # extra-ghci-libraries replaces extra-libraries for the interpreter. Same list as the 9.12/9.14
  # recipe (mingw_finalize_package_db, 5ea76e3d). Verified under wine on run 50715066232's
  # package: ghc -e and TH pass. Step h recaches.
  set_ghci_libs() { # <libs> <conf glob pattern>...
    local libs="$1" pat conf n
    shift
    for pat in "$@"; do
      local confs=("$PKG"/lib/package.conf.d/$pat)
      if [ ! -e "${confs[0]}" ]; then
        echo "FAIL: no $pat in package.conf.d"
        exit 1
      fi
      for conf in "${confs[@]}"; do
        GHCI_LIBS="$libs" perl -0777 -pi -e 'my $nl = /\r\n/ ? "\r\n" : "\n"; s/^extra-ghci-libraries:[^\n]*\n//m; $_ .= $nl unless /\n\z/; $_ .= "extra-ghci-libraries: $ENV{GHCI_LIBS}" . $nl;' "$conf"
        n=$(grep -c -- "^extra-ghci-libraries:.*\\b${libs##* }\\b" "$conf" || true)
        if [ "$n" -lt 1 ]; then
          echo "FAIL: $conf lacks extra-ghci-libraries with ${libs##* }"
          exit 1
        fi
      done
    done
  }
  set_ghci_libs "wsock32 user32 shell32 kernel32 advapi32 mingwex ws2_32 shlwapi ole32 rpcrt4 ntdll ucrtbase" 'base-*.conf' 'ghc-prim-*.conf'
  set_ghci_libs "gmp-10" 'ghc-bignum-*.conf'
  if grep -rF -- "$WORK" "$PKG/lib/package.conf.d"; then
    echo "FAIL: build-tree path left in package.conf.d"
    exit 1
  fi

  # (f2, the .llvm_addrsig strip, is gone: the zig wrapper compiles with -fno-addrsig.)

  # g. installed settings
  S="$PKG/lib/settings"
  cp "$SRC/_build/stage1/lib/settings" "$S"
  for k in "C compiler command:gcc" "Haskell CPP command:gcc" "ld command:ld" \
           "Merge objects command:ld" "ar command:ar"; do
    set_setting "$S" "${k%%:*}" "$T-${k#*:}.exe" set
  done
  set_setting "$S" "ranlib command" "" set
  if grep -qF '"C++ compiler command"' "$S"; then
    set_setting "$S" "C++ compiler command" "$T-g++.exe" set
  fi
  cp "$(dirname "${BASH_SOURCE[0]}")/windres.bat" "$PKG/bin/ghc_windres.bat"
  # PROTOTYPE OVERRIDE (recipe windres.bat untouched): under wine, cmd mis-tokenizes GHC's
  # --preprocessor="\"gcc\" \"-E\" ..." arg (escaped quotes), so the recipe batch's filter
  # does not drop it (see package.log:150). Corrected copy: put the toolchain on PATH and
  # pass GHC's args through unchanged via %*.
  printf '%s\r\n' \
    '@echo off' \
    'setlocal' \
    'set "TOOLDIR=%~dp0..\Library\bin\"' \
    'if not exist "%TOOLDIR%x86_64-w64-mingw32-windres.exe" set "TOOLDIR=%~dp0"' \
    'set "PATH=%TOOLDIR%;%PATH%"' \
    '"%TOOLDIR%x86_64-w64-mingw32-windres.exe" %*' \
    'exit /b %errorlevel%' > "$PKG/bin/ghc_windres.bat"
  # Mirror the conda prefix layout: <prefix>/Library/bin holds the m2w64 toolchain.
  ln -sfn "$WORK/wintool/Library" "$PKG/Library"
  set_setting "$S" "windres command" '$topdir/../bin/ghc_windres.bat' set
  set_setting "$S" "unlit command" '$topdir/bin/unlit' set
  set_setting "$S" "touch command" '$topdir/bin/touchy.exe' set
  set_setting "$S" "cross compiling" "NO" set
  set_setting "$S" "LLVM clang command" "clang" set
  set_setting "$S" "C compiler link flags" '-Wl,--subsystem,console -Wl,--enable-auto-import -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va -Wl,--image-base=0x10000 -Xlinker -L$topdir/stubs -Wl,--whole-archive,$topdir/stubs/libiob_compat.a,--no-whole-archive' pre
  set_setting "$S" "C compiler link flags" '-Wl,-L$topdir/winlibs/lib' app
  set_setting "$S" "ld flags" '--subsystem,console --enable-auto-import --disable-dynamicbase --disable-high-entropy-va --image-base=0x10000 -L$topdir/stubs -liob_compat -lmingw32_stubs -lmoldname -lmingwex -lmingw32 -lchkstk_ms -lgcc -lucrt -lkernel32 -ladvapi32' pre
  set_setting "$S" "ld flags" '-L$topdir/winlibs/lib' app
  # The real m2w64 gcc rejects --target=/-target (recorded by the cross configure); drop from every value.
  perl -pi -e 's/ ?--target=[^ "]+//g; s/ ?-target [^ "]+//g' "$S"
  if grep -qE -- '--target=|-target ' "$S"; then echo "FAIL: --target left in $S"; exit 1; fi
  grep -F -- '"C compiler flags"' "$S"

  # h. recache
  recache "$PKG/lib/package.conf.d"

  # i. smoke test (own log; also echoed into the phase log)
  sfile="$LOGS/package.log"   # run_phase already redirects this phase's output here
  mkdir -p "$SMOKE"
  printf 'main :: IO ()\nmain = putStrLn "hello"\n' > "$SMOKE/hello.hs"
  rm -f "$SMOKE/hello.exe" "$SMOKE"/hello.hi "$SMOKE"/hello.o
  # Optional wine smoke (WINE_SMOKE=1 and wine present): never fatal, informational only.
  if wine_opt_in; then
    {
      echo "== ghc.exe --numeric-version"
      pkg_wine "$PKG/bin/ghc.exe" --numeric-version
      echo "== ghc.exe --info (settings-derived)"
      pkg_wine "$PKG/bin/ghc.exe" --info | grep -E 'command|flags|Target platform|cross|Global Package DB|LibDir|Use LibFFI' || true
      echo "== ghc.exe -v -fno-embed-manifest hello.hs (LINK SMOKE, wine)"
      cd "$SMOKE"
      pkg_wine "$PKG/bin/ghc.exe" -v -fno-embed-manifest hello.hs -o hello_wine.exe
      echo "== hello_wine.exe"
      pkg_wine ./hello_wine.exe
    } 2>&1 || true
    # windres probe (non-fatal): default manifest-embedding build drives windres
    wdir="$WORK/smoke-windres"
    mkdir -p "$wdir"
    printf 'main :: IO ()\nmain = putStrLn "hello"\n' > "$wdir/hello.hs"
    rm -f "$wdir/hello.exe" "$wdir"/hello.hi "$wdir"/hello.o
    wres=FAIL
    if (cd "$wdir" && pkg_wine "$PKG/bin/ghc.exe" -v hello.hs -o hello.exe) > "$wdir/probe.log" 2>&1 && [ -f "$wdir/hello.exe" ]; then
      wres=OK
    fi
    echo "WINDRES PROBE (opt-in, non-fatal): $wres"
    grep -E 'windres|CreateProcess' "$wdir/probe.log" || true
    echo "$wres" > "$STAMPS/package.windres"
  fi
  # Gate (no wine): packaged exes are PE32+ x86-64, and a hello.exe linked by the cross ghc
  # (stage0/bin, stage1 target libs) through the zig wrapper is PE32+ x86-64 too.
  link_ok=1
  for f in "$PKG/bin/ghc.exe" "$PKG/bin/ghc-pkg.exe"; do
    if pe_check "$f"; then echo "PE32+ x86-64 OK: $f"; else echo "PE check FAILED: $f"; link_ok=0; fi
  done
  g="$(find "$SRC/_build/stage0/bin" -maxdepth 1 -type f -name '*ghc' 2>/dev/null | head -1)"
  if [ -z "$g" ]; then
    echo "PE check FAILED: no cross ghc in $SRC/_build/stage0/bin to link hello.exe"; link_ok=0
  else
    echo "smoke links against shipped package db: $PKG/lib/package.conf.d"
    ( cd "$SMOKE" && "$g" "-B$SRC/_build/stage1/lib" -clear-package-db -package-db "$PKG/lib/package.conf.d" hello.hs -o hello.exe ) || true
    if pe_check "$SMOKE/hello.exe"; then echo "PE32+ x86-64 OK: $SMOKE/hello.exe"; else echo "PE check FAILED: $SMOKE/hello.exe"; link_ok=0; fi
    # ffi: foreign import "wrapper"/"dynamic" exercises libffi (closures); the exe must be PE32+ and
    # must not import any ffi DLL (libffi is static). Same cross ghc invocation as hello.exe.
    if [ -f "$HERE/ffi_wrapper.hs" ]; then
      cp "$HERE/ffi_wrapper.hs" "$SMOKE/ffi_wrapper.hs"
      rm -f "$SMOKE/ffi_wrapper.exe" "$SMOKE"/ffi_wrapper.hi "$SMOKE"/ffi_wrapper.o
      ( cd "$SMOKE" && "$g" "-B$SRC/_build/stage1/lib" -clear-package-db -package-db "$PKG/lib/package.conf.d" ffi_wrapper.hs -o ffi_wrapper.exe ) || true
      if pe_check "$SMOKE/ffi_wrapper.exe"; then
        echo "PE32+ x86-64 OK: $SMOKE/ffi_wrapper.exe"
        dlls="$("$BIN/$T-objdump" -p "$SMOKE/ffi_wrapper.exe" 2>/dev/null | grep 'DLL Name' || true)"
        if [ -z "$dlls" ]; then
          echo "ffi check FAILED: objdump -p lists no 'DLL Name' lines for ffi_wrapper.exe (objdump unusable?)"; link_ok=0
        elif grep -qi 'DLL Name: .*ffi' <<< "$dlls"; then
          echo "ffi check FAILED: ffi_wrapper.exe imports an ffi DLL:"; grep -i 'ffi' <<< "$dlls"; link_ok=0
        else
          echo "ffi check OK: ffi_wrapper.exe imports no ffi DLL"
        fi
      else
        echo "PE check FAILED: $SMOKE/ffi_wrapper.exe"; link_ok=0
      fi
      if wine_opt_in && [ -f "$SMOKE/ffi_wrapper.exe" ]; then
        echo "ffi_wrapper.exe under wine (opt-in, non-fatal, expect 42): $(cd "$SMOKE" && wine_run ./ffi_wrapper.exe 2>&1 | tail -1 || true)"
      fi
    else
      echo "ffi check FAILED: $HERE/ffi_wrapper.hs missing"; link_ok=0
    fi
  fi
  if [ "$link_ok" = 1 ]; then
    echo PASS > "$STAMPS/package.smoke"
    echo "package smoke: PASS (PE format checks; $PKG)"
  else
    echo "FAIL: PE format checks failed (see $sfile)"
    tail -40 "$sfile"
    exit 1
  fi
}

# ---------------------------------------------------------------- driver
declare -A STATUS DUR
FAILED=""

phase_stamp() { # <phase> <stamp-file>: stamp contents, or n/a when the phase was NOT RUN
  if [ "${STATUS[$1]:-NOT RUN}" = "NOT RUN" ]; then echo n/a; else cat "$2" 2>/dev/null || echo n/a; fi
}

summary() {
  local n
  echo
  echo "================ SUMMARY ================"
  for n in "${PHASES[@]}"; do
    printf '%-10s %-8s %s\n' "$n" "${STATUS[$n]:-NOT RUN}" "${DUR[$n]:-}"
  done
  echo "stage1 hello.exe PE32+ check: $(phase_stamp stage1 "$STAMPS/stage1.smoke")"
  echo "stage2 ghc.exe PE32+ check  : $(phase_stamp stage2exe "$STAMPS/stage2exe.wine")"
  [ -f "$STAMPS/bindist.dir" ] && echo "bindist: $(cat "$STAMPS/bindist.dir")"
  echo "wintool bin                 : $(cat "$STAMPS/wintool.bin" 2>/dev/null || echo n/a)"
  echo "package smoke (PE checks)   : $(phase_stamp package "$STAMPS/package.smoke")"
  echo "package imports gate       : $(phase_stamp package "$STAMPS/package.imports")"
  echo "WORK: $WORK"
  du -sh "$WORK" 2>/dev/null
  echo "========================================="
}

run_phase() {
  local n="$1" log="$LOGS/$1.log" t0=$SECONDS rc d
  if [ -f "$STAMPS/$n.done" ]; then
    STATUS[$n]=SKIPPED; DUR[$n]="(stamp, earlier run took $(cat "$STAMPS/$n.done")s)"
    return 0
  fi
  echo ">>> phase $n  (log: $log)"
  ( set -eo pipefail; "ph_$n" ) > "$log" 2>&1
  rc=$?
  d=$((SECONDS - t0))
  if [ "$rc" -eq 0 ]; then
    echo "$d" > "$STAMPS/$n.done"
    STATUS[$n]=PASS; DUR[$n]="${d}s"
    return 0
  fi
  STATUS[$n]=FAIL; DUR[$n]="${d}s"; FAILED="$n"
  echo
  echo "FAILED phase: $n   (exit $rc)"
  echo "log: $log"
  grep -nE 'error|Error|cannot|undefined|not found|failed' "$log" | tail -40
  return 1
}

if [ -n "${FROM:-}" ]; then
  found=0
  for n in "${PHASES[@]}"; do
    [ "$n" = "$FROM" ] && found=1
    [ "$found" = 1 ] && rm -f "$STAMPS/$n.done"
  done
  [ "$found" = 1 ] || { echo "FROM=$FROM is not a phase: ${PHASES[*]}"; exit 2; }
  case "$FROM" in fetch|extract|winhost|wintool|wrappers|ffi|configure|nativecfg|hadrian)
    rm -f "$STAMPS/stage1.smoke" "$STAMPS/stage2exe.wine" "$STAMPS/bindist.dir" ;; esac
fi

echo "WORK=$WORK  ZIG=$ZIG  HJ=$HJ  FLAVOUR=$GHC_FLAVOUR"
if [ -n "${ONLY:-}" ]; then
  declare -F "ph_$ONLY" >/dev/null || { echo "ONLY=$ONLY is not a phase function"; exit 2; }
  rm -f "$STAMPS/$ONLY.done"
  run_phase "$ONLY" || true
  echo "ONLY=$ONLY: ${STATUS[$ONLY]:-NOT RUN} ${DUR[$ONLY]:-}"
else
  for n in "${PHASES[@]}"; do
    run_phase "$n" || break
    [ "$n" = "${STOP_AFTER:-}" ] && { echo "STOP_AFTER=$n: stopping"; break; }
  done
fi
summary
[ -z "$FAILED" ]
