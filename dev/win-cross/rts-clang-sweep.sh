#!/usr/bin/env bash
# Syntax-only sweep of GHC 9.2.8 Windows RTS + boot-lib cbits with the zig target compiler.
# Usage: bash rts-clang-sweep.sh
WORK=/var/tmp/ghc-win-cross-20261212
SRC=$WORK/src/ghc-9.2.8
TRACE=$WORK/logs/zigwrap.args
OUT=$WORK/sweep

cd "$SRC" || { echo "cannot cd $SRC"; exit 2; }
rm -rf "$OUT"; mkdir -p "$OUT"

# ---- 1. Extract flags from the most recent rts C compile in the trace ----
line=$(grep -E 'FINAL: .* -x c rts/[^ ]+\.c -o ' "$TRACE" | tail -n 1)
if [ -z "$line" ]; then
  echo "ERROR: no rts C compile line (FINAL: ... -x c rts/*.c -o ...) found in $TRACE" >&2
  exit 2
fi
final=${line#*FINAL: }
arr=()
eval "arr=( $final )" 2>/dev/null
if [ "${#arr[@]}" -lt 4 ]; then
  echo "ERROR: failed to parse FINAL args from trace line" >&2
  exit 2
fi
ZIG=${arr[0]}
if [ ! -x "$ZIG" ]; then
  ZIG=$(sed -n 's/^ZIG=//p' "$WORK/bin/.zigwrap" | head -n 1)
fi
if [ ! -x "$ZIG" ]; then
  echo "ERROR: zig binary not found ($ZIG)" >&2
  exit 2
fi

# arr[0]=zig arr[1]=cc ; filter the rest
flags=()
i=2
n=${#arr[@]}
while [ "$i" -lt "$n" ]; do
  a=${arr[$i]}
  case "$a" in
    -x|-o|-MF|-MT|-MQ) i=$((i+2)); continue ;;
    -c|-S|-E|-M|-MM|-MD|-MMD|-MG|-MP|-pipe) ;;
    *.c) ;;
    *) flags+=("$a") ;;
  esac
  i=$((i+1))
done
if [ "${#flags[@]}" -lt 3 ]; then
  echo "ERROR: too few flags survived filtering" >&2
  exit 2
fi
flags+=(-fsyntax-only -Wno-everything)

FLAGS_STR=$(printf '%q ' "${flags[@]}")
export FLAGS_STR ZIG OUT SRC
printf '%s\n' "$ZIG cc $FLAGS_STR" > "$OUT/flags.txt"

# ---- 2. File lists ----
list=$OUT/files.txt
{
  # rts: all .c except posix/, ELF/MachO linkers, linux-only sm files
  find rts -name '*.c' \
    -not -path 'rts/posix/*' \
    -not -path 'rts/linker/Elf*' -not -path 'rts/linker/MachO*' \
    -not -path 'rts/linker/elf_*' -not -path 'rts/linker/macho_*' \
    -not -path 'rts/sm/*-linux*' \
    -not -path 'rts/adjustor/Native[iPIS]*' \
    -not -path 'rts/rts/*'
  ls libraries/ghc-prim/cbits/*.c libraries/ghc-bignum/cbits/*.c \
     libraries/base/cbits/*.c libraries/Win32/cbits/*.c \
     libraries/directory/cbits/*.c libraries/time/lib/cbits/*.c \
     libraries/bytestring/cbits/*.c libraries/text/cbits/*.c \
     libraries/ghc-heap/cbits/*.c libraries/process/cbits/*.c \
     libraries/process/cbits/win32/*.c 2>/dev/null
} 2>/dev/null | sort -u > "$list"
# rts.cabal.in c-sources has conditionals; globs above are used (posix/ excluded).

# ---- 3. Parallel compile ----
worker() {
  f=$1
  cd "$SRC" || exit 1
  extra=()
  case "$f" in
    libraries/*)
      pkg=${f#libraries/}; pkg=${pkg%%/*}
      for d in "libraries/$pkg/include" "libraries/$pkg/lib/include" \
               "_build/stage1/libraries/$pkg/build/include" \
               _build/stage1/lib includes _build/stage1/rts/build/include; do
        [ -d "$d" ] && extra+=("-I$d")
      done ;;
  esac
  name=${f//\//_}
  eval "fl=( $FLAGS_STR )"
  "$ZIG" cc "${fl[@]}" "${extra[@]}" "$f" 2> "$OUT/$name.err" >/dev/null
  rc=$?
  [ "$rc" -ne 0 ] && echo "!! exit $rc" >> "$OUT/$name.err"
  echo "$f" > "$OUT/$name.src"
  exit 0
}
export -f worker
xargs -a "$list" -P 8 -I{} bash -c 'worker "$1"' _ {}

# ---- 4. Summary ----
{
  checked=$(wc -l < "$list")
  nfiles=0; nerr=0
  for src in "$OUT"/*.src; do
    f=$(cat "$src"); e=${src%.src}.err
    c=$(grep -c ': error: ' "$e")
    if [ "$c" -gt 0 ]; then
      nfiles=$((nfiles+1)); nerr=$((nerr+c))
      echo "$f: $c errors"
      grep ': error: ' "$e" | head -n 3 | sed 's/^/    /'
    elif grep -q '^!! exit' "$e"; then
      echo "$f: FAILED with no clang error line ($(tail -n 1 "$e"))"
    fi
  done
  echo
  echo "TOTAL: files checked=$checked files with errors=$nfiles total errors=$nerr"
  echo
  echo "Distinct error messages (count, message):"
  cat "$OUT"/*.err | grep ': error: ' | sed 's/^.*: error: //' \
    | sort | uniq -c | sort -rn
} | tee "$OUT/summary.txt"
