#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

# Package set from win-cross-ghc.sh outer shell (pixi exec specs).
specs=(
  "zig_impl_$ZPLAT" "zig_win-64=0.18.0=gnu_*" llvm-tools lld
  "ghc==9.2.8" "cabal==3.10.3.0"
  python perl autoconf automake make m4 patch sed tar xz
  binutils_impl_win-64 file pkgconf gmp libffi libiconv ncurses curl
)
case "$(uname -s)" in
  Linux) specs+=(gcc_linux-64 gxx_linux-64 clang_linux-64 clangxx_linux-64 binutils) ;;
  # UNVERIFIED: osx-arm64 builds of binutils_impl_win-64 exist on conda-forge
  Darwin) specs+=(clang_osx-arm64 clangxx_osx-arm64) ;;
esac

micromamba create -y -r "$WORK/mamba-root" -p "$BP" \
  -c conda-forge/label/zig_dev -c conda-forge --override-channels "${specs[@]}"

# win-64 prefix for gmp/libffi/iconv (ph_winhost)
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

# win-64 toolchain prefix with the m2w64 sysroot (ph_wintool)
micromamba create -y -r "$WORK/mamba-root" -p "$WINTOOL" --platform win-64 \
  -c conda-forge --override-channels \
  "gcc_win-64>=15" binutils_impl_win-64 libgcc-devel_win-64 "m2w64-sysroot_win-64=12" libiconv

[ -f "$ZIG_MINGW_SYSROOT/usr/include/_mingw.h" ] || { echo "FAIL: no usr/include/_mingw.h under $ZIG_MINGW_SYSROOT"; exit 1; }
[ -x "$BP/bin/$T-gcc" ] || { echo "FAIL: $BP/bin/$T-gcc missing (expected from zig_win-64)"; ls "$BP/bin" | grep -i -E 'mingw|zig' || true; exit 1; }
echo "zig: $(ls "$BP"/bin/*-zig 2>/dev/null | head -1)"
