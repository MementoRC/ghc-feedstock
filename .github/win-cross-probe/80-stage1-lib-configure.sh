#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
setup_env
cd "$SRC"

sc="$SRC/hadrian/cfg/system.config"
sc_get() { sed -n "s/^$1[ \t]*=[ \t]*//p" "$sc" | head -1; }

# measured: prototype base config.log:7 (keys and flag order as Hadrian/Cabal ran them)
cc="$(sc_get cc)"
[ -n "$cc" ] || { echo "FAIL: no cc in system.config"; exit 1; }
cc_args="$(sc_get conf-cc-args-stage1)"
ld_args="$(sc_get conf-gcc-linker-args-stage1)"
cpp_args="$(sc_get conf-cpp-args-stage1)"
echo "lib configure: CC=$cc CFLAGS=$cc_args"

# Run each package configure as Cabal does: cross_compiling=yes, --host plus --build=$BUILD_TRIPLE.
rm -rf "$WORK/libcfg"
for p in "${PROBE_LIBS[@]}"; do
  src="$SRC/libraries/$p"
  if [ ! -f "$src/configure" ]; then
    echo "SKIPPED: $p has no configure script"
    continue
  fi
  d="$WORK/libcfg/$p"; mkdir -p "$d"
  run_cfg() { # <configure path>
    (cd "$d" && cross_compiling=yes "$1" --with-compiler=ghc '--prefix=${pkgroot}/..' \
      "CFLAGS=$cc_args -I$SRC/_build/stage1/lib -iquote $src -I$SRC/includes" \
      "LDFLAGS=$ld_args" "CPPFLAGS=$cpp_args -I$SRC/_build/stage1/lib" \
      --host=x86_64-w64-mingw32 --with-cc="$cc" --quiet --disable-option-checking \
      CC="$cc" --host=x86_64-windows --build="$BUILD_TRIPLE")
  }
  if ! run_cfg "$src/configure" > "$LOGS/libcfg-$p.log" 2>&1; then
    echo "out-of-tree configure failed for $p; retrying from a copy"
    rm -rf "$d"; mkdir -p "$d"; cp -a "$src/." "$d/"
    run_cfg "$d/configure" > "$LOGS/libcfg-$p.log" 2>&1 \
      || { echo "FAIL: configure for $p"; tail -n 20 "$LOGS/libcfg-$p.log"; exit 1; }
  fi
  echo "configured: $p"
done

# One real Cabal configure (rts setup-config), as in win-cross-ghc.sh:1013
rm -rf "$SRC/_build/stage1/rts/setup-config"
hrun rts-setup-config _build/stage1/rts/setup-config
[ -f "$SRC/_build/stage1/rts/setup-config" ] || { echo "FAIL: rts setup-config not produced"; exit 1; }
echo "OK: rts setup-config"
