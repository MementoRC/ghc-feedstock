#!/usr/bin/env bash
# Round 2: zig cc x86_64-windows-gnu probes for ghc 9.2.8 win-64 link flags,
# plus a prototype x86_64-w64-mingw32-gcc wrapper that filters unsupported args.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/win-cross-smoke2-out"

if [ "${WCS_INNER:-}" != "1" ]; then
  case "$(uname -m)" in
    x86_64) subdir=linux-64 ;;
    aarch64|arm64) subdir=linux-aarch64 ;;
    *) echo "unsupported build host: $(uname -m)"; exit 1 ;;
  esac
  exec env WCS_INNER=1 pixi exec -c conda-forge/label/zig_dev -c conda-forge \
    -s "zig_impl_$subdir" -s llvm-tools -- bash "$0"
fi

rm -rf "$OUT"; mkdir -p "$OUT/bin"; cd "$OUT" || exit 1
ZIG=""
IFS=: read -r -a dirs <<< "$PATH"
for d in "${CONDA_PREFIX:-}/bin" "${dirs[@]}"; do
  for f in "$d"/*-zig; do [ -x "$f" ] && { ZIG="$f"; break 2; }; done
done
[ -n "$ZIG" ] || { echo "no zig"; exit 1; }
WINE="$(command -v wine || command -v wine64 || true)"
echo "zig: $ZIG ($("$ZIG" version))  wine: ${WINE:-none}"

# Prototype wrapper: drop args zig rejects or provides implicitly.
cat > bin/x86_64-w64-mingw32-gcc <<EOF
#!/usr/bin/env bash
args=()
for a in "\$@"; do
  case "\$a" in
    -Wl,--enable-auto-import|-Wl,--disable-auto-import) ;;
    -Wl,--disable-dynamicbase) args+=("\${WRAP_NODYN:--Wl,--no-dynamicbase}") ;;
    -Wl,--disable-high-entropy-va) [ -n "\${WRAP_NOHEVA:-}" ] && args+=("\$WRAP_NOHEVA") ;;
    -lucrt|-lchkstk_ms) ;;
    *) args+=("\$a") ;;
  esac
done
exec "$ZIG" cc -target x86_64-windows-gnu "\${args[@]}"
EOF
chmod +x bin/x86_64-w64-mingw32-gcc
GCC="$OUT/bin/x86_64-w64-mingw32-gcc"

zcc() { "$ZIG" cc -target x86_64-windows-gnu "$@"; }
run() {
  local name="$1"; shift
  if "$@" >"$name.log" 2>&1; then echo "PASS $name"
  else echo "FAIL $name: $(grep -m1 -iE 'error|undefined|unable|not found|unknown|unsupported' "$name.log" | cut -c1-200)"; fi
}
hdr() {
  [ -f "$1" ] || return 0
  local h; h="$(llvm-readobj --file-headers "$1" 2>/dev/null)"
  echo "     ImageBase=$(echo "$h" | awk '/ImageBase:/{print $2}')  StackReserve=$(echo "$h" | awk '/SizeOfStackReserve:/{print $2}')"
  echo "     DllChars: $(echo "$h" | awk '/DLLCharacteristics/{p=1} p{print} p&&/\]/{exit}' | grep -oE 'IMAGE_DLL_CHARACTERISTICS_[A-Z_]+' | sed 's/IMAGE_DLL_CHARACTERISTICS_//' | tr '\n' ' ')"
  echo "     reloc section: $(llvm-objdump -h "$1" 2>/dev/null | grep -c '\.reloc')"
}
wrun() { [ -n "$WINE" ] && [ -f "$1" ] && echo "     wine $1: $(WINEDEBUG=-all "$WINE" "./$1" 2>&1 | tail -1)"; }

cat > hello.c <<'EOF'
#include <stdio.h>
int main(void) { printf("hello\n"); return 0; }
EOF
cat > data_dll.c <<'EOF'
__declspec(dllexport) int counter = 42;
EOF
cat > data_exe.c <<'EOF'
#include <stdio.h>
extern int counter;   /* deliberately NO dllimport: needs auto-import / pseudo-relocs */
int main(void) { printf("counter=%d\n", counter); return 0; }
EOF

echo "== raw flag probes"
run a01_imgbase_low   zcc hello.c -o a01.exe -Wl,--image-base=0x10000;      hdr a01.exe; wrun a01.exe
run a02_nodynbase     zcc hello.c -o a02.exe -Wl,--no-dynamicbase;          hdr a02.exe
run a03_dynbase       zcc hello.c -o a03.exe -Wl,--dynamicbase;             hdr a03.exe
run a04_noheva_gnu    zcc hello.c -o a04.exe -Wl,--disable-high-entropy-va; hdr a04.exe
run a05_noheva_alt    zcc hello.c -o a05.exe -Wl,--no-high-entropy-va;      hdr a05.exe
run a06_heva          zcc hello.c -o a06.exe -Wl,--high-entropy-va;         hdr a06.exe
run a07_stack         zcc hello.c -o a07.exe -Wl,--stack,8388608;           hdr a07.exe
run a08_low_nodyn     zcc hello.c -o a08.exe -Wl,--image-base=0x10000 -Wl,--no-dynamicbase; hdr a08.exe; wrun a08.exe
run a09_libs_no_ucrt  zcc hello.c -o a09.exe -lmoldname -lmingwex -lmingw32 -lgcc -lkernel32 -ladvapi32 -lws2_32 -lshell32 -luser32 -ldbghelp -lpsapi -lwinmm -lole32 -lrpcrt4 -lshlwapi -lgdi32
echo "== auto-import (data from DLL without dllimport)"
run a10_data_dll      zcc -shared data_dll.c -o datadll.dll -Wl,--out-implib,libdatadll.dll.a
run a11_data_exe      zcc data_exe.c -o a11.exe -L. -ldatadll;              wrun a11.exe
echo "== wrapper with the full ghc 9.2.8 stage1 link line (build.sh:1607-1608)"
FULL=(-Wl,--subsystem,console -Wl,--enable-auto-import -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va -Wl,--image-base=0x10000 -lmoldname -lmingwex -lmingw32 -lchkstk_ms -lgcc -lucrt -lkernel32 -ladvapi32)
run w01_full          "$GCC" hello.c -o w01.exe "${FULL[@]}";                hdr w01.exe; wrun w01.exe
run w02_full_dataimp  "$GCC" data_exe.c -o w02.exe -L. -ldatadll "${FULL[@]}"; wrun w02.exe
echo "== logs in $OUT"
