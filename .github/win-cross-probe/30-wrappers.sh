#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
setup_env

REAL="$BP/bin/$T-gcc"   # package gcc front end; honors ZIG_MINGW_SYSROOT (raw `zig cc` does not)
# UNVERIFIED: zig binary name on the osx-arm64 package
ZIG="$(ls "$BP"/bin/*-zig | head -1)"
GCCLIB="$(ls -d "$WINTOOL"/Library/lib/gcc/x86_64-w64-mingw32/* | sort -V | tail -1)"
echo "gcc libdir: $GCCLIB"

cp "$PROBE/cc-wrapper.sh" "$BIN/.ccwrap"
mkmode() { # <mode> <name>...
  local mode="$1" name; shift
  for name in "$@"; do
    cat > "$BIN/$T-$name" <<EOF
#!/usr/bin/env bash
export WRAP_MODE=$mode WRAP_REAL='$REAL' WRAP_ZIG='$ZIG' WRAP_INC='$WINHOST/Library/include'
export WRAP_LIB='$WINHOST/Library/lib' WRAP_STUBS='$STUBS' WRAP_GCCLIB='$GCCLIB'
export ZIG_MINGW_SYSROOT='$ZIG_MINGW_SYSROOT'
exec bash '$BIN/.ccwrap' "\$@"
EOF
  done
}
mkmode cc gcc cc
mkmode c++ g++ c++
# configure only caches the g++ path; it routes to the same C++ path

mkmode cpp cpp

# GNU mingw ld from binutils_impl_win-64 (needs pe-bigobj-x86-64)
gld="$BP/bin/$T-ld"
[ -x "$gld" ] || gld="$BP/bin/$T-ld.bfd"
[ -x "$gld" ] || { echo "FAIL: no GNU mingw ld in $BP/bin"; exit 1; }
"$gld" --help | grep -q pe-bigobj-x86-64 || { echo "FAIL: $gld lacks pe-bigobj-x86-64"; exit 1; }
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$gld" > "$BIN/$T-ld"

for t in ar ranlib nm objdump objcopy strip dlltool; do
  llvm="$BP/bin/llvm-$t"
  [ -x "$llvm" ] || { echo "WARNING: llvm-$t missing"; llvm=false; }
  printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$llvm" > "$BIN/$T-$t"
done

# windres: GNU windres, preprocessor through the gcc wrapper
printf '#!/usr/bin/env bash\nexec %q -E -xc -DRC_INVOKED "$@"\n' "$BIN/$T-gcc" > "$BIN/rc-cpp"
gwr="$BP/bin/$T-windres"
[ -x "$gwr" ] || { echo "FAIL: no $T-windres in $BP/bin"; exit 1; }
cat > "$BIN/$T-windres" <<EOF
#!/usr/bin/env bash
args=()
for a in "\$@"; do
  case "\$a" in
    --preprocessor=*) args+=("--preprocessor=$BIN/rc-cpp") ;;
    --preprocessor-arg=*) ;;
    *) args+=("\$a") ;;
  esac
done
exec '$gwr' "\${args[@]}"
EOF
chmod +x "$BIN"/*

for s in chkstk_ms mingw32_stubs iob_compat; do
  "$BIN/$T-gcc" -c "$PROBE/portable/support/$s.c" -o "$STUBS/$s.o"
  rm -f "$STUBS/lib$s.a"
  "$BIN/$T-ar" rcs "$STUBS/lib$s.a" "$STUBS/$s.o"
done
ls -l "$STUBS"
