#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
setup_env

d="$WORK/sanity"; rm -rf "$d"; mkdir -p "$d"; cd "$d"
printf 'int main(void){return 0;}\n' > t.c
"$BIN/$T-gcc" -### -c t.c > out.txt 2>&1 || true
cat out.txt
# driver shows --sysroot=, cc1 shows -isysroot; -### quotes args
re=$(printf '%s' "$ZIG_MINGW_SYSROOT/usr" | sed 's/[][\.*^$+?(){}|]/\\&/g')
grep -Eq -e "--sysroot=$re\"?([[:space:]]|\$)" -e "-isysroot\"?[[:space:]]+\"?$re\"?([[:space:]]|\$)" out.txt || {
  echo "FAIL: neither --sysroot= nor -isysroot $ZIG_MINGW_SYSROOT/usr in -### output; sysroot mode not engaged"; exit 1; }
echo "OK: sysroot mode engaged"
