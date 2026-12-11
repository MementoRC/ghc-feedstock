#!/bin/bash

set -exu

# Platform predicate, defined once: linux-* and osx-* are unix, everything else
# is the MinGW-w64 UCRT build run under MSYS2 bash (rattler-build interpreter: bash).
is_unix() {
  [[ "${target_platform}" == linux-* || "${target_platform}" == osx-* ]]
}

# Hadrian flavour, one value per platform
if is_unix; then
  FLAVOUR="quick"
else
  # quick overflows PE/COFF relocations on 9.2, quickest is the working flavour
  FLAVOUR="quickest"
fi

# Hadrian 9.2 races on DerivedConstants.h with many jobs
hadrian_jobs=$(( ${CPU_COUNT:-1} > 4 ? 4 : ${CPU_COUNT:-1} ))

# Append $2 to the value of settings key $1 in file $3 (once)
append_setting() {
  KEY="$1" VAL="$2" perl -pi -e 's#("\Q$ENV{KEY}\E", ")([^"]*)#$1.$2.(index($2,$ENV{VAL})<0 ? " $ENV{VAL}" : "")#e' "$3"
}

# Use the prefixed conda tools in a GHC settings file
use_conda_tools() {
  TC="${CONDA_TOOLCHAIN_HOST}" perl -pi -e 's#"[/\w]*?(ar|clang|clang\+\+|ld|ranlib|llc|objdump|opt)"#"$ENV{TC}-$1"#' "$1"
}

update_settings() {
  append_setting "C compiler flags" "${extra_cflags}" "$1"
  append_setting "C++ compiler flags" "${extra_cflags}" "$1"
  append_setting "C compiler link flags" "${extra_link}" "$1"
  append_setting "ld flags" "${extra_ld}" "$1"
  use_conda_tools "$1"
  if [[ "${target_platform}" == osx-* ]]; then
    perl -pi -e 's#("ar command", ")[^"]*#$1llvm-ar#; s#("ar flags", ")[^"]*#$1qcs#' "$1"
    TC="${CONDA_TOOLCHAIN_HOST}" perl -pi -e 's#("(clang|llc|opt|ranlib) command", ")[^"]*#$1$ENV{TC}-$2#' "$1"
  fi
}

# ===========================================================================
# BEGIN non-unix (MinGW-w64) blocks. Transplantable: only this region and the
# one-line `else` calls in the main flow below are specific to the non-unix build.
# Under rattler-build, PREFIX/BUILD_PREFIX/SRC_DIR/RECIPE_DIR arrive as
# drive-letter paths. After mingw_env, the plain names hold the MSYS form (/c/...,
# for bash only) and the *_M names the mixed form (C:/..., for every native tool,
# since MSYS2_ARG_CONV_EXCL=* disables argument path conversion).
# ===========================================================================

mingw_env() {
  export MSYSTEM=MINGW64
  export MSYS2_PATH_TYPE=inherit
  export MSYS2_ARG_CONV_EXCL='*'
  export CHERE_INVOKING=1

  # The real environment values must be drive-letter paths, never %VAR% placeholders
  for v in PREFIX BUILD_PREFIX SRC_DIR RECIPE_DIR; do
    case "${!v}" in
      *%*) echo "ERROR: ${v}='${!v}' holds an unexpanded placeholder" >&2; exit 1 ;;
    esac
  done

  PREFIX_M="$(cygpath -m "${PREFIX}")"
  BUILD_PREFIX_M="$(cygpath -m "${BUILD_PREFIX}")"
  SRC_DIR_M="$(cygpath -m "${SRC_DIR}")"
  RECIPE_DIR_M="$(cygpath -m "${RECIPE_DIR}")"
  PREFIX="$(cygpath -u "${PREFIX}")"
  BUILD_PREFIX="$(cygpath -u "${BUILD_PREFIX}")"
  SRC_DIR="$(cygpath -u "${SRC_DIR}")"
  RECIPE_DIR="$(cygpath -u "${RECIPE_DIR}")"

  TOOLBIN="${BUILD_PREFIX_M}/Library/bin"
  TOOLBIN_U="${BUILD_PREFIX}/Library/bin"
  STUBS_LIB_DIR="${BUILD_PREFIX_M}/Library/lib"
  MINGW_SYSROOT="${BUILD_PREFIX_M}/Library/x86_64-w64-mingw32/sysroot/usr/lib"

  cd "${SRC_DIR}"

  # Clean PATH: conda's PATH may carry unexpanded %BUILD_PREFIX% placeholders.
  # Library/usr/bin holds the MSYS2 tools (m2-coreutils, m2-bash, ...).
  export PATH="${BUILD_PREFIX}/Library/bin:${BUILD_PREFIX}/Library/usr/bin:${BUILD_PREFIX}/ghc-bootstrap/bin:${BUILD_PREFIX}/bin:/c/Windows/System32:/c/Windows"

  export CABAL="${BUILD_PREFIX_M}/bin/cabal"
  export CABAL_DIR="$(cygpath -w "${SRC_DIR}/.cabal")"
  PYTHON_M="${BUILD_PREFIX_M}/python.exe"
  export GHC="${BUILD_PREFIX_M}/ghc-bootstrap/bin/ghc.exe"
  export LIBRARY_PATH="${BUILD_PREFIX_M}/Library/lib${LIBRARY_PATH:+;}${LIBRARY_PATH:-}"

  # GCC toolchain matches the bootstrap GHC
  export CC="x86_64-w64-mingw32-gcc"
  export CXX="x86_64-w64-mingw32-g++"
  export CPP="x86_64-w64-mingw32-cpp"
  export LD="${TOOLBIN}/x86_64-w64-mingw32-ld.exe"
  export AR="${TOOLBIN}/x86_64-w64-mingw32-ar.exe"
  export RANLIB="${TOOLBIN}/x86_64-w64-mingw32-ranlib.exe"

  # Expand conda variables in the flags (a backslash path would turn \b into a backspace)
  for v in CFLAGS CXXFLAGS LDFLAGS; do
    export "${v}=$(printf '%s' "${!v:-}" | perl -pe "s|%BUILD_PREFIX%|${BUILD_PREFIX_M}|g; s|%PREFIX%|${PREFIX_M}|g; s|%SRC_DIR%|${SRC_DIR_M}|g")"
  done

  # Drop flags that do not work with MinGW (lld is MSVC mode here, use bfd)
  for v in CFLAGS CXXFLAGS LDFLAGS; do
    export "${v}=$(printf '%s' "${!v}" | perl -pe 's/-nostdlib//g; s/-fuse-ld=lld/-fuse-ld=bfd/g; s/-Wl,-defaultlib:[^ ]*//g; s/-fstack-protector-strong//g; s/-fms-runtime-lib=dll//g; s/-fdebug-prefix-map=[^ ]*//g; s/-isystem [^ ]*//g')"
  done

  export CFLAGS="-I${BUILD_PREFIX_M}/Library/include ${CFLAGS}"
  export CXXFLAGS="-I${BUILD_PREFIX_M}/Library/include ${CXXFLAGS}"
  export LDFLAGS="-L${BUILD_PREFIX_M}/Library/lib ${LDFLAGS}"

  # Windows shell-folder variables: cabal.exe (getAppUserDataDirectory) needs real
  # Windows-form values. Keep what the runner provides, default otherwise.
  export LC_ALL=C LANG=C
  HOME_U="${SRC_DIR}/.home"
  mkdir -p "${HOME_U}/AppData/Roaming" "${HOME_U}/AppData/Local/Temp"
  export HOME="${HOME_U}"
  export USERPROFILE="$(cygpath -w "${HOME_U}")"
  export APPDATA="$(cygpath -w "${APPDATA:-${HOME_U}/AppData/Roaming}")"
  export LOCALAPPDATA="$(cygpath -w "${LOCALAPPDATA:-${HOME_U}/AppData/Local}")"
  export SYSTEMROOT="${SYSTEMROOT:-C:\\Windows}"
  export WINDIR="${WINDIR:-${SYSTEMROOT}}"
  export TEMP="$(cygpath -w "${TEMP:-${HOME_U}/AppData/Local/Temp}")"
  export TMP="${TEMP}"
  export TMPDIR="${TEMP}"
  mkdir -p "$(cygpath -u "${APPDATA}")" "$(cygpath -u "${LOCALAPPDATA}")" "$(cygpath -u "${TEMP}")"

  # autoconf looks for m4 in bin
  mkdir -p "${BUILD_PREFIX}/bin"
  cp "${BUILD_PREFIX}/Library/usr/bin/m4.exe" "${BUILD_PREFIX}/bin/" 2>/dev/null || true

  rm -rf "${SRC_DIR}/.cabal" "${HOME}/.cabal"
}

# Bootstrap GHC tweaks: stub libraries, settings, time package
mingw_bootstrap() {
  # windres.bat shipped with ghc-bootstrap calls findstr without a path
  # (perl is native Windows: it only opens mixed C:/ paths, so every file passed to it is mixed)
  if [[ -f "${BUILD_PREFIX}/ghc-bootstrap/bin/windres.bat" ]]; then
    perl -pi -e 's/findstr/C:\\Windows\\System32\\findstr/g' "${BUILD_PREFIX_M}/ghc-bootstrap/bin/windres.bat"
  fi

  # ___chkstk_ms stub library
  ${CC} -c "${RECIPE_DIR_M}/support/chkstk_ms.c" -o "${SRC_DIR_M}/chkstk_ms.o"
  ${AR} rcs "${STUBS_LIB_DIR}/libchkstk_ms.a" "${SRC_DIR_M}/chkstk_ms.o"

  # UCRT timezone symbols (__imp__timezone/__imp__tzname) needed by the bootstrap time package
  ${CC} -c "${RECIPE_DIR_M}/support/mingw32_stubs.c" -o "${SRC_DIR_M}/mingw32_stubs.o"
  ${AR} rcs "${STUBS_LIB_DIR}/libmingw32_stubs.a" "${SRC_DIR_M}/mingw32_stubs.o"
  export LDFLAGS="${LDFLAGS} -lchkstk_ms"

  # windres wrapper
  cp "${RECIPE_DIR}/support/windres.bat" "${TOOLBIN_U}/"
  ls -l "${TOOLBIN_U}/x86_64-w64-mingw32-cpp.exe" || true
  ls -l "${TOOLBIN_U}/x86_64-w64-mingw32-gcc.exe" || true

  # Bootstrap settings: conda MinGW toolchain with C:/ paths (GHC cannot exec /c/... paths)
  settings_file="${BUILD_PREFIX_M}/ghc-bootstrap/lib/settings"
  perl -pi -e "s#(C compiler command\", \")[^\"]*#\$1${TOOLBIN}/x86_64-w64-mingw32-gcc.exe#" "${settings_file}"
  perl -pi -e "s#(Haskell CPP command\", \")[^\"]*#\$1${TOOLBIN}/x86_64-w64-mingw32-gcc.exe#" "${settings_file}"
  perl -pi -e "s#(C\+\+ compiler command\", \")[^\"]*#\$1${TOOLBIN}/x86_64-w64-mingw32-g++.exe#" "${settings_file}"
  perl -pi -e "s#(ld command\", \")[^\"]*#\$1${TOOLBIN}/x86_64-w64-mingw32-ld.exe#" "${settings_file}"
  perl -pi -e "s#(Merge objects command\", \")[^\"]*#\$1${TOOLBIN}/x86_64-w64-mingw32-ld.exe#" "${settings_file}"
  perl -pi -e "s#(ar command\", \")[^\"]*#\$1${TOOLBIN}/x86_64-w64-mingw32-ar.exe#" "${settings_file}"
  perl -pi -e "s#(ranlib command\", \")[^\"]*#\$1${TOOLBIN}/x86_64-w64-mingw32-ranlib.exe#" "${settings_file}"
  perl -pi -e "s#(dllwrap command\", \")[^\"]*#\$1false#" "${settings_file}"
  perl -pi -e "s#(windres command\", \")[^\"]*#\$1${TOOLBIN}/windres.bat#" "${settings_file}"
  perl -pi -e "s#-I\\\$tooldir/mingw/include#-I${BUILD_PREFIX_M}/Library/include#g" "${settings_file}"
  perl -pi -e "s#(C compiler flags\", \")([^\"]*)#\$1\$2 -I${BUILD_PREFIX_M}/Library/include -I${PREFIX_M}/Library/include#" "${settings_file}"
  perl -pi -e "s#(C\+\+ compiler flags\", \")([^\"]*)#\$1\$2 -I${BUILD_PREFIX_M}/Library/include -I${PREFIX_M}/Library/include#" "${settings_file}"
  perl -pi -e "s#(Haskell CPP flags\", \")[^\"]*#\$1-E -undef -traditional-cpp -I${BUILD_PREFIX_M}/Library/include -I${PREFIX_M}/Library/include#" "${settings_file}"
  perl -pi -e "s#(C compiler link flags\", \")([^\"]*)#\$1\$2 -L${STUBS_LIB_DIR} -lmingw32_stubs#" "${settings_file}"
  perl -pi -e "s#(ld flags\", \")([^\"]*)#\$1\$2 -L${STUBS_LIB_DIR} -lmingw32_stubs#" "${settings_file}"
  # GNU ld (bfd), never lld, on MinGW
  perl -pi -e 's/-fuse-ld=lld/-fuse-ld=bfd/g' "${settings_file}"
  cat "${settings_file}"

  # bootstrap time package references the UCRT-less timezone symbols; link the stubs
  time_conf=$(find "${BUILD_PREFIX_M}/ghc-bootstrap/lib/package.conf.d" -name "time-*.conf" | head -1)
  if grep -q "extra-lib-dirs:" "${time_conf}"; then
    perl -pi -e "s#(extra-lib-dirs:.*)#\$1 ${STUBS_LIB_DIR}#" "${time_conf}"
  else
    echo "extra-lib-dirs: ${STUBS_LIB_DIR}" >> "${time_conf}"
  fi
  if grep -q "extra-libraries:" "${time_conf}"; then
    perl -pi -e "s#(extra-libraries:.*)#\$1 mingw32_stubs#" "${time_conf}"
  else
    echo "extra-libraries: mingw32_stubs" >> "${time_conf}"
  fi
  "${BUILD_PREFIX_M}/ghc-bootstrap/bin/ghc-pkg" recache
  cat "${time_conf}"

  "${GHC}" --version
}

# Hadrian is linked against the bootstrap time package: pass the stubs explicitly.
# -j1: parallel ghc-pkg updates race on package.cache.
mingw_hadrian() {
  for _try in 1 2 3; do
    (cd "${SRC_DIR}/hadrian" && "${CABAL}" v2-build -j1 \
      --ghc-options="-optl-L${STUBS_LIB_DIR} -optl-lmingw32_stubs" hadrian) && break
    if [ "${_try}" -lt 3 ]; then
      echo "cabal v2-build hadrian failed (attempt ${_try}), retrying in 10s"
      rm -rf "${SRC_DIR}/hadrian/dist-newstyle/tmp" || true
      sleep 10
    else
      exit 1
    fi
  done
  hadrian_bin=$(find "${SRC_DIR}/hadrian/dist-newstyle" -name hadrian.exe -type f | head -1)
  test -f "${hadrian_bin}"
  hadrian=("${hadrian_bin}" "-j${hadrian_jobs}" --directory "${SRC_DIR_M}")
}

mingw_configure() {
  export ac_cv_lib_ffi_ffi_call=yes
  export ac_cv_use_system_libffi=yes
  export UseSystemMingw=YES
  export WindowsToolchainAutoconf=NO
  export WINDOWS_TOOLCHAIN_AUTOCONF=no
  export UseSystemFfi=YES
  export CXX_STD_LIB_LIBS="stdc++"

  # configure reads these from the environment, not from the bootstrap settings
  for t in ADDR2LINE:addr2line AS:as CXXFILT:c++filt ELFEDIT:elfedit GPROF:gprof NM:nm OBJCOPY:objcopy OBJDUMP:objdump READELF:readelf SIZE:size STRINGS:strings STRIP:strip; do
    export "${t%%:*}=${TOOLBIN}/x86_64-w64-mingw32-${t##*:}.exe"
  done
  export ac_cv_prog_CC="${TOOLBIN}/x86_64-w64-mingw32-gcc.exe"
  export ac_cv_prog_CXX="${CXX}"
  export ac_cv_prog_CPP="${CPP}"
  export ac_cv_prog_AR="${AR}"
  export ac_cv_prog_LD="${LD}"
  export ac_cv_prog_NM="${NM}"
  export ac_cv_prog_RANLIB="${RANLIB}"
  export ac_cv_prog_STRIP="${STRIP}"
  export ac_cv_prog_OBJDUMP="${OBJDUMP}"
  export ac_cv_path_CC="${TOOLBIN}/x86_64-w64-mingw32-gcc.exe"
  export ac_cv_path_CXX="${TOOLBIN}/x86_64-w64-mingw32-g++.exe"
  export CC="${ac_cv_path_CC}" CXX="${ac_cv_path_CXX}"

  ./configure \
    --prefix="${PREFIX_M}" \
    --enable-distro-toolchain \
    --with-intree-gmp=no \
    --with-system-libffi=yes \
    --with-curses-includes="${PREFIX_M}/Library/include" \
    --with-curses-libraries="${PREFIX_M}/Library/lib" \
    --with-ffi-includes="${PREFIX_M}/Library/include" \
    --with-ffi-libraries="${PREFIX_M}/Library/lib" \
    --with-gmp-includes="${PREFIX_M}/Library/include" \
    --with-gmp-libraries="${PREFIX_M}/Library/lib" \
    --with-iconv-includes="${PREFIX_M}/Library/include" \
    --with-iconv-libraries="${PREFIX_M}/Library/lib" \
    || { echo "configure failed; config.log tail:" >&2; tail -40 config.log >&2; exit 1; }
}

# Hadrian system.config
mingw_system_config() {
  config_file="${SRC_DIR_M}/hadrian/cfg/system.config"
  perl -pi -e "s#(^python\\s*=).*#\$1 ${PYTHON_M}#" "${config_file}"
  perl -pi -e "s#%PREFIX%#${PREFIX_M}#g; s#%BUILD_PREFIX%#${BUILD_PREFIX_M}#g; s#%SRC_DIR%#${SRC_DIR_M}#g" "${config_file}"
  # Cabal mangles absolute /c/... paths into relative ones; use C:/...
  perl -pi -e 's#^([a-z-]+dir)\s*=\s*/c/#$1 = C:/#g' "${config_file}"
  perl -pi -e 's#^use-system-mingw\s*=\s*.*$#use-system-mingw = YES#' "${config_file}"
  # hadrian copies inplace/mingw into _build on this platform; conda supplies the real toolchain
  for d in include lib bin share; do
    mkdir -p "${SRC_DIR}/inplace/mingw/${d}"
    : > "${SRC_DIR}/inplace/mingw/${d}/__placeholder__"
  done
  perl -pi -e 's#^windows-toolchain-autoconf\s*=\s*.*$#windows-toolchain-autoconf = NO#' "${config_file}"
  perl -pi -e 's#^use-system-ffi\s*=\s*.*$#use-system-ffi = YES#' "${config_file}"
  perl -pi -e 's#^intree-gmp\s*=\s*.*#intree-gmp = NO#' "${config_file}"
  # Hadrian regenerates every settings file from this input: set windres here
  if grep -q -i -E '^(settings-windres-command|windres)[[:space:]]*=' "${config_file}"; then
    perl -pi -e "s#^((?:settings-windres-command|windres)\\s*=\\s*).*#\${1}${TOOLBIN}/windres.bat#" "${config_file}"
  else
    echo "WARNING: no windres key found in ${config_file}"
  fi
  grep -n -i windres "${config_file}" || true

  # Hadrian regenerates the stage settings from these keys: carry the link flags here
  # (same strings as mingw_stage1_settings, appended to the end of each key's line)
  echo "system.config settings-/conf- keys before link flag edit:"
  grep -n -E 'settings-|conf-' "${config_file}" || true
  sc_link_flags="-Wl,--subsystem,console -Wl,--enable-auto-import -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va -Wl,--image-base=0x10000 -Xlinker -L${STUBS_LIB_DIR} -Xlinker -L${MINGW_SYSROOT}"
  sc_link_flags="${sc_link_flags} -Xlinker -lmoldname -Xlinker -lmingwex -Xlinker -lmingw32 -Xlinker -lchkstk_ms -Xlinker -lgcc -Xlinker -lucrt -Xlinker -lkernel32 -Xlinker -ladvapi32 -Xlinker -lmingw32_stubs"
  sc_ld_flags="--subsystem,console --enable-auto-import --disable-dynamicbase --disable-high-entropy-va --image-base=0x10000 -L${STUBS_LIB_DIR} -L${MINGW_SYSROOT} -lmoldname -lmingwex -lmingw32 -lchkstk_ms -lgcc -lucrt -lkernel32 -ladvapi32 -lmingw32_stubs"
  for key in settings-c-compiler-link-flags conf-gcc-linker-args-stage1 conf-gcc-linker-args-stage2; do
    if grep -q -E "^${key}[[:space:]]*=" "${config_file}"; then
      SC_FLAGS="${sc_link_flags}" perl -pi -e 's#^(\Q'"${key}"'\E\s*=.*?)\s*$#$1 $ENV{SC_FLAGS}\n#' "${config_file}"
    else
      echo "WARNING: no ${key} key found in ${config_file}"
    fi
  done
  for key in settings-ld-flags conf-ld-linker-args-stage1 conf-ld-linker-args-stage2; do
    if grep -q -E "^${key}[[:space:]]*=" "${config_file}"; then
      SC_FLAGS="${sc_ld_flags}" perl -pi -e 's#^(\Q'"${key}"'\E\s*=.*?)\s*$#$1 $ENV{SC_FLAGS}\n#' "${config_file}"
    else
      echo "WARNING: no ${key} key found in ${config_file}"
    fi
  done
  echo "system.config settings-/conf- keys after link flag edit:"
  grep -n -E 'settings-|conf-' "${config_file}" || true
}

# stage0 settings now exist: add include paths for ffi.h, gmp.h, ... before building libraries
mingw_stage0_settings() {
  stage0_settings="${SRC_DIR_M}/_build/stage0/lib/settings"
  perl -pi -e "s#(C compiler flags\", \")([^\"]*)(\")#\$1\$2 -I${PREFIX_M}/Library/include -I${BUILD_PREFIX_M}/Library/include\$3#" "${stage0_settings}"
  perl -pi -e "s#(C\+\+ compiler flags\", \")([^\"]*)(\")#\$1\$2 -I${PREFIX_M}/Library/include -I${BUILD_PREFIX_M}/Library/include\$3#" "${stage0_settings}"
  perl -pi -e "s#(windres command\", \")[^\"]*#\$1${TOOLBIN}/windres.bat#" "${stage0_settings}"
  grep "C compiler flags\|C++ compiler flags\|windres command" "${stage0_settings}"
}

# stage1 settings (created by stage2:exe:ghc-bin) drive the installed GHC and stage2 libs
mingw_stage1_settings() {
  "${SRC_DIR}/_build/stage1/bin/ghc.exe" --version || echo "WARNING: stage1 ghc.exe --version failed (exit $?)"

  stage1_settings="${SRC_DIR_M}/_build/stage1/lib/settings"
  link_flags="-Wl,--subsystem,console -Wl,--enable-auto-import -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va -Wl,--image-base=0x10000 -Xlinker -L${STUBS_LIB_DIR} -Xlinker -L${MINGW_SYSROOT}"
  link_flags="${link_flags} -Xlinker -lmoldname -Xlinker -lmingwex -Xlinker -lmingw32 -Xlinker -lchkstk_ms -Xlinker -lgcc -Xlinker -lucrt -Xlinker -lkernel32 -Xlinker -ladvapi32"
  ld_flags="--subsystem,console --enable-auto-import --disable-dynamicbase --disable-high-entropy-va --image-base=0x10000 -L${STUBS_LIB_DIR} -L${MINGW_SYSROOT} -lmoldname -lmingwex -lmingw32 -lchkstk_ms -lgcc -lucrt -lkernel32 -ladvapi32"
  perl -pi -e "s#(C compiler link flags\", \")#\$1${link_flags} #" "${stage1_settings}"
  perl -pi -e "s#(ld flags\", \")#\$1${ld_flags} #" "${stage1_settings}"
  perl -pi -e "s#(windres command\", \")[^\"]*#\$1${TOOLBIN}/windres.bat#" "${stage1_settings}"
  grep "windres command" "${stage1_settings}"

  # touchy was built with stage0 settings (no --enable-auto-import); stage1 ghc needs a working one
  touchy_out="${SRC_DIR}/_build/stage1/lib/bin/touchy.exe"
  rm -f "${touchy_out}"
  mkdir -p "$(dirname "${touchy_out}")"
  "${CC}" "${SRC_DIR_M}/utils/touchy/touchy.c" -o "$(cygpath -m "${touchy_out}")" \
    -Wl,--enable-auto-import -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va \
    -Wl,--image-base=0x10000 -lucrt -lkernel32
  test -f "${touchy_out}"
}

# Binary distribution + install (replaces `hadrian install` on this platform)
mingw_install() {
  # Fake mingw tree for the bindist rules; created only now so it cannot shadow stage builds
  mkdir -p "${SRC_DIR}/_build/mingw"/{include,lib,bin,share}
  for d in include lib bin share; do
    echo "conda-forge provides the MinGW toolchain" > "${SRC_DIR}/_build/mingw/${d}/__placeholder__"
  done

  "${hadrian[@]}" binary-dist-dir --prefix="${PREFIX_M}" "${HADRIAN_FLAGS[@]}" --freeze1 --freeze2
  bindist_dir=$(find "${SRC_DIR}/_build/bindist" -maxdepth 1 -name "ghc-${PKG_VERSION}-*" -type d | head -1)
  test -n "${bindist_dir}"
  cp -r "${bindist_dir}"/* "${PREFIX}"/

  # Use the conda-forge toolchain instead of the bundled mingw
  rm -rf "${PREFIX}/lib/mingw"
  mkdir -p "${PREFIX}/lib/mingw"/{include,lib,bin,share}
  for d in include lib bin share; do
    echo "conda-forge provides the MinGW toolchain" > "${PREFIX}/lib/mingw/${d}/__unused__"
  done
}

# Installed settings: conda MinGW tool names, relocatable lib dir
mingw_installed_settings() {
  settings_file_m="$(cygpath -m "${settings_file}")"
  perl -pi -e 's#((?:C compiler|C\+\+ compiler|Haskell CPP|ld|Merge objects|ar|ranlib) command",\s*")[^"]*-(gcc|g\+\+|ld|ar|ranlib)(?:.exe)?#$1x86_64-w64-mingw32-$2.exe#' "${settings_file_m}"
  perl -pi -e 's#(compiler link flags",\s*"[^"]*)#$1 -Wl,-L\$topdir/../../lib#' "${settings_file_m}"
  perl -pi -e 's#(ld flags",\s*"[^"]*)#$1 -L\$topdir/../../lib#' "${settings_file_m}"
}

# ===========================================================================
# END non-unix blocks
# ===========================================================================

if is_unix; then
  export MergeObjsCmd=${LD_GOLD:-${LD}}
  export M4=${BUILD_PREFIX}/bin/m4
  export PYTHON=${BUILD_PREFIX}/bin/python
  export PATH=${BUILD_PREFIX}/ghc-bootstrap/bin${PATH:+:}${PATH:-}

  export CABAL="${BUILD_PREFIX}/bin/cabal"
  export CABAL_DIR="${SRC_DIR}/.cabal"
else
  mingw_env
fi

CONFIGURE_ARGS=(
  --prefix="${PREFIX}"
  --with-system-libffi=yes
  --with-curses-includes="${PREFIX}"/include
  --with-curses-libraries="${PREFIX}"/lib
  --with-ffi-includes="${PREFIX}"/include
  --with-ffi-libraries="${PREFIX}"/lib
  --with-gmp-includes="${PREFIX}"/include
  --with-gmp-libraries="${PREFIX}"/lib
  --with-iconv-includes="${PREFIX}"/include
  --with-iconv-libraries="${PREFIX}"/lib
)
HADRIAN_FLAGS=(--flavour="${FLAVOUR}" --docs=none --progress-info=none)

mkdir -p "${CABAL_DIR}" && "${CABAL}" user-config init
if ! is_unix; then
  env | grep -iE '^(appdata|localappdata|userprofile|home|systemroot|windir|temp|tmp)=' || true
  echo "cabal paths: CABAL_DIR=${CABAL_DIR}"
  printf '%s\n' "${CABAL_DIR}" | od -c | head -3
fi
"${CABAL}" v2-update

if [[ "${target_platform}" == osx-* ]]; then
  # build_alias/host_alias interfere with configure scripts
  unset build_alias
  unset host_alias

  triple="${CONDA_TOOLCHAIN_HOST}"
  extra_cflags="-fno-lto -Wno-strict-prototypes"
  extra_link="-fno-lto -Wl,-L${PREFIX}/lib -Wl,-liconv -Wl,-L${PREFIX}/lib/ghc-${PKG_VERSION}/lib -Wl,-liconv_compat"
  extra_ld="-L${PREFIX}/lib -liconv -L${PREFIX}/lib/ghc-${PKG_VERSION}/lib -liconv_compat"

  # Shim so that linking against conda-forge libiconv resolves _iconv_open
  mkdir -p "${PREFIX}/lib/ghc-${PKG_VERSION}/lib"
  ${CC} -dynamiclib -o "${PREFIX}/lib/ghc-${PKG_VERSION}/lib/libiconv_compat.dylib" "${RECIPE_DIR}/osx_iconv_compat.c" \
    -L"${PREFIX}/lib" -liconv \
    -Wl,-rpath,"${PREFIX}/lib" \
    -install_name "${PREFIX}/lib/ghc-${PKG_VERSION}/lib/libiconv_compat.dylib"

  # osx-arm64: DYLD_INSERT_LIBRARIES aborts arm64e system binaries; use the
  # fallback path so stage1 tools find conda dylibs (libtinfow) without
  # shadowing system libraries
  if [[ "${target_platform}" != "osx-arm64" ]]; then
    export DYLD_INSERT_LIBRARIES="${PREFIX}/lib/libiconv.dylib:${PREFIX}/lib/ghc-${PKG_VERSION}/lib/libiconv_compat.dylib"
    export DYLD_LIBRARY_PATH="${BUILD_PREFIX}/lib:${PREFIX}/lib:${DYLD_LIBRARY_PATH:-}"
  else
    export DYLD_FALLBACK_LIBRARY_PATH="${PREFIX}/lib:${BUILD_PREFIX}/lib:/usr/local/lib:/usr/lib"
  fi

  # Only archiver that avoids mismatched arch errors when linking
  export AR=llvm-ar
  export ac_cv_path_ac_pt_CC=""
  export ac_cv_path_ac_pt_CXX=""
  export DEVELOPER_DIR=""
  for tool in AR CC CXX LD RANLIB; do
    export ac_cv_prog_${tool}="${!tool}"
    export ac_cv_path_${tool}="${!tool}"
  done

  update_settings "$(find "${BUILD_PREFIX}"/ghc-bootstrap -name settings | head -n 1)"
  hadrian=("${SRC_DIR}"/hadrian/build "-j${hadrian_jobs}")
elif is_unix; then
  arch=$(uname -m)
  triple="${arch}-unknown-linux"
  extra_cflags="-Wno-strict-prototypes"
  extra_link="-Wl,-L${BUILD_PREFIX}/lib -Wl,-L${PREFIX}/lib -Wl,-rpath,${BUILD_PREFIX}/lib -Wl,-rpath,${PREFIX}/lib"
  extra_ld="-L${BUILD_PREFIX}/lib -L${PREFIX}/lib -rpath ${BUILD_PREFIX}/lib -rpath ${PREFIX}/lib"

  export LIBRARY_PATH="${BUILD_PREFIX}/lib:${PREFIX}/lib${LIBRARY_PATH:+:}${LIBRARY_PATH:-}"
  export LD_LIBRARY_PATH="${BUILD_PREFIX}/lib:${PREFIX}/lib${LD_LIBRARY_PATH:+:}${LD_LIBRARY_PATH:-}"

  (cd "${SRC_DIR}"/hadrian/ && ${CABAL} v2-build -j hadrian)
  hadrian_bin=$(find "${SRC_DIR}"/hadrian/dist-newstyle/build -name hadrian -type f | head -1)
  hadrian=("${hadrian_bin}" "-j${hadrian_jobs}" --directory "${SRC_DIR}")
else
  mingw_bootstrap
  mingw_hadrian
fi

if is_unix; then
  # configure wrongly detects -no-pie support with clang, see fix-no-pie-detection-configure.patch
  CONF_GCC_SUPPORTS_NO_PIE=YES ./configure --build="${triple}" --host="${triple}" "${CONFIGURE_ARGS[@]}"
else
  mingw_configure
fi

if [[ "${target_platform}" == osx-* ]]; then
  system_config="${SRC_DIR}"/hadrian/cfg/system.config
  perl -pi -e "s#${BUILD_PREFIX}/bin/##" "${system_config}"
  perl -pi -e 's#(=\s+)(ar)$#$1llvm-$2#' "${system_config}"
  perl -pi -e "s#(=\\s+)(clang|clang\\+\\+|llc|nm|opt|ranlib)\$#\$1${triple}-\$2#" "${system_config}"
  perl -pi -e "s#(conf-gcc-linker-args-stage[12].*?= )#\$1-Wl,-L${PREFIX}/lib -Wl,-rpath,${PREFIX}/lib #" "${system_config}"
  perl -pi -e "s#(conf-ld-linker-args-stage[12].*?= )#\$1-L${PREFIX}/lib -rpath ${PREFIX}/lib #" "${system_config}"
fi
if ! is_unix; then
  mingw_system_config
fi

"${hadrian[@]}" stage1:exe:ghc-bin "${HADRIAN_FLAGS[@]}"
if is_unix; then
  update_settings "${SRC_DIR}"/_build/stage0/lib/settings
else
  mingw_stage0_settings
fi
# Generate RTS headers first; hadrian 9.2 does not order them before rts C compiles
"${hadrian[@]}" _build/stage1/lib/DerivedConstants.h _build/stage1/lib/ghcautoconf.h _build/stage1/lib/ghcplatform.h "${HADRIAN_FLAGS[@]}"
if is_unix; then
  "${hadrian[@]}" stage1:lib:ghc "${HADRIAN_FLAGS[@]}"
else
  # Parallel package registration can race; hadrian is incremental, so retry.
  # Native ghc-pkg.exe needs a Windows-form path (not /d/...).
  ghcpkg="${SRC_DIR}/_build/stage0/bin/ghc-pkg.exe"
  _s1db="$(cygpath -m "${SRC_DIR}/_build/stage1/lib/package.conf.d")"
  _s1recache() {
    if [[ -x "${ghcpkg}" ]]; then
      "${ghcpkg}" recache --package-db="${_s1db}" || true
    fi
  }
  _s1recache
  for _t in 1 2 3; do
    "${hadrian[@]}" stage1:lib:ghc "${HADRIAN_FLAGS[@]}" && break
    [[ ${_t} -eq 3 ]] && exit 1
    echo "stage1:lib:ghc failed (attempt ${_t}), recache and retry"
    "${ghcpkg}" --package-db="${_s1db}" list --simple-output exceptions process || true
    ls "${SRC_DIR}/_build/stage1/lib/package.conf.d" | grep -E 'exceptions|process' || true
    _s1recache
    sleep 5
  done
fi
if is_unix; then
  update_settings "${SRC_DIR}"/_build/stage0/lib/settings
fi
"${hadrian[@]}" stage2:exe:ghc-bin "${HADRIAN_FLAGS[@]}" --freeze1
if is_unix; then
  update_settings "${SRC_DIR}"/_build/stage1/lib/settings
else
  mingw_stage1_settings
fi
"${hadrian[@]}" stage2:lib:ghc "${HADRIAN_FLAGS[@]}" --freeze1
if is_unix; then
  "${hadrian[@]}" install --prefix="${PREFIX}" "${HADRIAN_FLAGS[@]}" --freeze1 --freeze2
else
  mingw_install
fi

# Make the installed settings relocatable and drop build-time paths
settings_file=$(find "${PREFIX}"/lib/ -name settings | head -1)
if is_unix; then
  if [[ "${target_platform}" == osx-* ]]; then
    append_setting "C compiler flags" "-fno-lto" "${settings_file}"
    append_setting "C++ compiler flags" "-fno-lto" "${settings_file}"
    append_setting "C compiler link flags" '-v -fuse-ld=lld -fno-lto -fno-use-linker-plugin -Wl,-L$topdir/../../../lib -Wl,-rpath,$topdir/../../../lib -liconv -Wl,-L$topdir/../lib -Wl,-rpath,$topdir/../lib -liconv_compat' "${settings_file}"
    perl -pi -e 's#-undefined\s+dynamic_lookup##g; s#-dead_strip(_dylibs)?##g' "${settings_file}"
  else
    topdir_arch='$topdir'/${arch}-linux-ghc-${PKG_VERSION}
    append_setting "C compiler link flags" "-Wl,-L${topdir_arch} -Wl,-rpath,${topdir_arch} -Wl,-L"'$topdir'"/../../../lib -Wl,-rpath,"'$topdir'"/../../../lib" "${settings_file}"
    append_setting "ld flags" "-L${topdir_arch} -rpath ${topdir_arch} -L"'$topdir'"/../../../lib -rpath "'$topdir'"/../../../lib" "${settings_file}"
    perl -pi -e 's#("C compiler supports -no-pie", ")[^"]*#$1YES#' "${settings_file}"
  fi
  for p in "${BUILD_PREFIX}" "${PREFIX}"; do
    perl -pi -e "s#(-Wl,-L|-Wl,-rpath,|-L|-rpath )${p}/lib(\\s|\"|\\))#\$2#g" "${settings_file}"
  done
  use_conda_tools "${settings_file}"
  perl -pi -e "s#(${BUILD_PREFIX}|${PREFIX})/(bin|lib)/##g" "${settings_file}"
else
  mingw_installed_settings
fi

# GHCi loads a package's extra-libraries through the C compiler, which
# returns sysroot files (libc.so ld script, glibc 2.17 librt.so) that
# cannot be loaded into the running ghc. c, m, rt, dl and pthread are
# already in the ghc process, so give ghci a harmless list instead.
if [[ "${target_platform}" == linux-* ]]; then
  _pkgdb="${PREFIX}/lib/ghc-${PKG_VERSION}/lib/package.conf.d"
  ls "${_pkgdb}"/ghc-prim-*.conf "${_pkgdb}"/unix-*.conf
  for conf in "${_pkgdb}"/ghc-prim-*.conf "${_pkgdb}"/unix-*.conf; do
    grep -q '^extra-ghci-libraries:' "${conf}" || echo 'extra-ghci-libraries: util' >> "${conf}"
  done
  "${PREFIX}/bin/ghc-pkg" recache
fi

mkdir -p "${PREFIX}"/etc/bash_completion.d
cp utils/completion/ghc.bash "${PREFIX}"/etc/bash_completion.d/ghc

# Package cache is invalid on installation, regenerated on activation
if is_unix; then
  rm -f "${PREFIX}"/lib/*ghc-"${PKG_VERSION}"/lib/package.conf.d/package.cache
  rm -f "${PREFIX}"/lib/*ghc-"${PKG_VERSION}"/lib/package.conf.d/package.cache.lock
else
  rm -f "${PREFIX}"/lib/package.conf.d/package.cache "${PREFIX}"/lib/package.conf.d/package.cache.lock
fi

mkdir -p "${PREFIX}/etc/conda/activate.d"
if is_unix; then
  cp "${RECIPE_DIR}/activate.sh" "${PREFIX}/etc/conda/activate.d/${PKG_NAME}_activate.sh"
else
  cp "${RECIPE_DIR}/activate.bat" "${PREFIX}/etc/conda/activate.d/ghc_activate.bat"
fi

# Link dynamic libraries with the -ghc<version> suffix to their unsuffixed names
find "${PREFIX}/lib" -name "*-ghc${PKG_VERSION}.dylib" -o -name "*-ghc${PKG_VERSION}.so" | while read -r lib; do
  base_lib="${lib//-ghc${PKG_VERSION}./.}"
  if [[ ! -e "${base_lib}" ]]; then
    ln -s "$(basename "${lib}")" "${base_lib}"
  fi
done
