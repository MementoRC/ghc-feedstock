#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
setup_env

cd "$SRC"
rm -rf _build config.cache autom4te.cache
export cross_compiling=yes
export CC="$BIN/$T-gcc" CXX="$BIN/$T-g++" CPP="$BIN/$T-gcc -E" LD="$BIN/$T-ld"
export AR="$BIN/$T-ar" NM="$BIN/$T-nm" RANLIB="$BIN/$T-ranlib" STRIP="$BIN/$T-strip" OBJDUMP="$BIN/$T-objdump"
export ac_cv_prog_CC="$CC" ac_cv_path_CC="$CC" ac_cv_prog_CXX="$CXX" ac_cv_path_CXX="$CXX"
export ac_cv_prog_CPP="$CPP" ac_cv_prog_AR="$AR" ac_cv_prog_LD="$LD" ac_cv_prog_NM="$NM"
export ac_cv_prog_RANLIB="$RANLIB" ac_cv_prog_STRIP="$STRIP" ac_cv_prog_OBJDUMP="$OBJDUMP"
export Windres="$BIN/$T-windres" ac_cv_path_Windres="$BIN/$T-windres" ac_cv_prog_Windres="$BIN/$T-windres"
export ac_cv_lib_ffi_ffi_call=yes ac_cv_use_system_libffi=yes UseSystemFfi=YES

wl="$WINHOST/Library"
args=(--prefix="$WORK/prefix"
  --build="$NATIVE_TRIPLE" --host="$NATIVE_TRIPLE" --target="$T"
  --with-intree-gmp=no --with-system-libffi=yes
  --with-curses-includes="$CP/include" --with-curses-libraries="$CP/lib"
  --with-ffi-includes="$wl/include" --with-ffi-libraries="$wl/lib"
  --with-gmp-includes="$wl/include" --with-gmp-libraries="$wl/lib"
  --with-iconv-includes="$wl/include" --with-iconv-libraries="$wl/lib")
dt=()
if grep -q -- 'distro-toolchain' configure; then dt=(--enable-distro-toolchain); fi

if ! ./configure "${args[@]}" ${dt[@]+"${dt[@]}"}; then
  if [ "${#dt[@]}" -gt 0 ]; then
    echo "NOTE: retrying without --enable-distro-toolchain"
    ./configure "${args[@]}" || { tail -60 config.log; exit 1; }
  else
    tail -60 config.log; exit 1
  fi
fi
