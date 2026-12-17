#!/usr/bin/env bash
# Mingw CC wrapper. Env from the per-name stub: WRAP_MODE (cc|c++|cpp), WRAP_REAL, WRAP_ZIG,
# WRAP_INC, WRAP_LIB, WRAP_STUBS, WRAP_GCCLIB, ZIG_MINGW_SYSROOT.
orig=("$@")

# Expand GHC @response files (one double-quoted arg per line, \\ \" \n escaped).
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

args=(); link=1; query=0; shared=0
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
    -lmsvcrt) args+=("-lucrt") ;;
    -lchkstk_ms|-fuse-ld=*) ;;
    -Wl,--disable-dynamicbase) args+=("-Wl,--no-dynamicbase") ;;
    -c|-S|-E|-M|-MM) link=0; args+=("$a") ;;
    -shared) link=0; shared=1; args+=("$a") ;;
    -r) link=0; args+=("$a") ;;
    -print-*|-\#\#\#) query=1; args+=("$a") ;;
    --target=*|-target=*) ;;
    -target|--target) i=$((i+1)) ;;
    *) args+=("$a") ;;
  esac
done

if [ "$WRAP_MODE" = c++ ]; then
  # TODO: sysroot mode is C only (C++ exits 1); keep the prototype raw zig c++ path
  # without the sysroot until sysroot mode supports C++.
  unset ZIG_MINGW_SYSROOT
  post=(-L"$WRAP_GCCLIB")
  [ "$link" = 1 ] && post+=(-L"$WRAP_LIB" -L"$WRAP_STUBS" -liob_compat)
  exec "$WRAP_ZIG" c++ -target x86_64-windows-gnu -Wno-macro-redefined -fno-sanitize=undefined \
    -isystem "$WRAP_INC" "${args[@]}" "${post[@]}"
fi

if [ "$WRAP_MODE" = cpp ]; then
  exec "$WRAP_REAL" -E -fno-sanitize=undefined -isystem "$WRAP_INC" "${args[@]}"
fi

if [ "$query" = 1 ]; then
  exec "$WRAP_REAL" "${args[@]}"
fi

post=()
if [ "$link" = 1 ] || [ "$shared" = 1 ]; then post=(-L"$WRAP_GCCLIB"); fi
if [ "$link" = 1 ]; then
  post+=(-L"$WRAP_LIB" "-Wl,--image-base=${WRAP_IMAGE_BASE:-0x10000}")
  post+=(-L"$WRAP_STUBS" -liob_compat)
fi
exec "$WRAP_REAL" -Wno-macro-redefined -fno-sanitize=undefined -isystem "$WRAP_INC" "${args[@]}" "${post[@]}"
