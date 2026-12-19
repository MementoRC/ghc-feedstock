#!/usr/bin/env bash
# Smoke test: zig cc as an x86_64-windows-gnu (UCRT) toolchain on linux-64 or linux-aarch64,
# using the link flags of ghc 9.2.8 win-64 (dev/v9.2.8-win-64-stage2 build.sh:1535-1609).
# Usage: bash win-cross-smoke.sh   (writes results under ./win-cross-smoke-out next to this script)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/win-cross-smoke-out"

if [ "${WCS_INNER:-}" != "1" ]; then
  command -v pixi >/dev/null || { echo "pixi not found"; exit 1; }
  case "$(uname -m)" in
    x86_64) subdir=linux-64 ;;
    aarch64|arm64) subdir=linux-aarch64 ;;
    *) echo "unsupported build host: $(uname -m)"; exit 1 ;;
  esac
  for spec in "zig_impl_$subdir" zig_impl; do
    echo "== trying pixi exec with spec: $spec"
    if WCS_INNER=1 pixi exec -c conda-forge/label/zig_dev -c conda-forge \
         -s "$spec" -s llvm-tools -- bash "$0"; then
      exit 0
    fi
  done
  echo "pixi exec failed for all specs"; exit 1
fi

rm -rf "$OUT"; mkdir -p "$OUT"; cd "$OUT" || exit 1

ZIG=""
IFS=: read -r -a dirs <<< "$PATH"
for d in "${CONDA_PREFIX:-}/bin" "${dirs[@]}"; do
  for f in "$d"/*-zig "$d"/zig; do
    [ -x "$f" ] && { ZIG="$f"; break 2; }
  done
done
[ -n "$ZIG" ] || { echo "no zig binary found on PATH"; exit 1; }
echo "zig: $ZIG ($("$ZIG" version 2>&1))"
RES=""
for d in "${CONDA_PREFIX:-}/bin" "${dirs[@]}"; do
  for f in "$d"/*-resinator; do [ -x "$f" ] && { RES="$f"; break 2; }; done
done
echo "resinator: ${RES:-none}"
echo "llvm-readobj: $(command -v llvm-readobj || echo none)"
echo "llvm-windres: $(command -v llvm-windres || echo none)"
echo "wine: $(command -v wine || command -v wine64 || echo none)"

zcc() { "$ZIG" cc -target x86_64-windows-gnu "$@"; }
run() {
  local name="$1"; shift
  if "$@" >"$name.log" 2>&1; then echo "PASS $name"
  else echo "FAIL $name: $(grep -m1 -iE 'error|undefined|unable|not found|unknown' "$name.log" | cut -c1-200)"; fi
}
hdr() {
  [ -f "$1" ] || return 0
  echo "     $(llvm-readobj --file-headers "$1" 2>/dev/null | grep -E 'ImageBase' | tr -s ' ')"
  echo "     DllChars: $(llvm-readobj --file-headers "$1" 2>/dev/null | grep -A12 'DLLCharacteristics' | grep -oE 'IMAGE_DLL_CHARACTERISTICS_[A-Z_]+' | tr '\n' ' ')"
  echo "     imports: $(llvm-objdump -p "$1" 2>/dev/null | grep 'DLL Name' | awk '{print $3}' | sort -u | tr '\n' ' ')"
}

cat > hello.c <<'EOF'
#include <stdio.h>
#include <stdlib.h>
int main(void) { printf("hello %s\n", getenv("PATH") ? "path" : "nopath"); return 0; }
EOF
cat > big.c <<'EOF'
#include <stdio.h>
int main(void) { volatile char buf[65536]; buf[0] = 1; buf[65535] = 2; printf("%d\n", buf[0] + buf[65535]); return 0; }
EOF
cat > lib.c <<'EOF'
__declspec(dllexport) int add2(int a, int b) { return a + b; }
EOF
cat > test.rc <<'EOF'
STRINGTABLE
BEGIN
  1, "hello"
END
EOF
printf '%s\n' -O1 -DFROM_RSP=1 > flags.rsp

echo "== results"
run t01_plain        zcc hello.c -o t01.exe;                                           hdr t01.exe
run t02_imgbase_9x   zcc hello.c -o t02.exe -Wl,--image-base=0x140000000;              hdr t02.exe
run t03_imgbase_92   zcc hello.c -o t03.exe -Wl,--image-base=0x10000 -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va; hdr t03.exe
run t04_autoimport   zcc hello.c -o t04.exe -Wl,--enable-auto-import
run t05_subsystem    zcc hello.c -o t05.exe -Wl,--subsystem,console
run t06_moldname     zcc hello.c -o t06.exe -lmoldname
run t07_mingw_libs   zcc hello.c -o t07.exe -lmingwex -lmingw32 -lucrt -lkernel32 -ladvapi32 -lws2_32 -lshell32 -luser32 -ldbghelp -lpsapi -lwinmm
run t08_chkstk_lib   zcc big.c -o t08.exe -lchkstk_ms
run t09_chkstk_impl  zcc big.c -o t09.exe
run t10_lgcc         zcc hello.c -o t10.exe -lgcc
run t11_ghc92_full   zcc hello.c -o t11.exe -Wl,--subsystem,console -Wl,--enable-auto-import -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va -Wl,--image-base=0x10000 -lmoldname -lmingwex -lmingw32 -lchkstk_ms -lgcc -lucrt -lkernel32 -ladvapi32; hdr t11.exe
run t12_ghc92_noold  zcc hello.c -o t12.exe -Wl,--subsystem,console -Wl,--enable-auto-import -Wl,--disable-dynamicbase -Wl,--disable-high-entropy-va -Wl,--image-base=0x10000 -lmingwex -lmingw32 -lucrt -lkernel32 -ladvapi32; hdr t12.exe
run t13_dll_implib   zcc -shared lib.c -o add2.dll -Wl,--out-implib,libadd2.dll.a
run t14_rspfile      zcc @flags.rsp hello.c -o t14.exe
run t15_objonly      zcc -c hello.c -o hello.o
run t16_llvm_ar      llvm-ar rcs libhello.a hello.o
if command -v llvm-windres >/dev/null; then
  run t17_llvm_windres llvm-windres --target=pe-x86-64 -i test.rc -o test_rc.o --no-preprocess
fi
if [ -n "$RES" ]; then
  run t18_resinator "$RES" /fo test.res test.rc
fi
WINE="$(command -v wine || command -v wine64 || true)"
if [ -n "$WINE" ]; then
  for e in t01 t11 t12; do [ -f $e.exe ] && echo "     wine $e: $("$WINE" ./$e.exe 2>&1 | tail -1)"; done
fi
echo "== logs in $OUT"
