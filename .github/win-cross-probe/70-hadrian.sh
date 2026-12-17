#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
setup_env

"$CABAL" user-config init || true
"$CABAL" v2-update
cd "$SRC/hadrian"

# conda-forge ghc 9.2.8 hsc2hs wrapper is broken (glues --cflag/--lflag into one arg)
mkdir -p "$WORK/bootbin"
# UNVERIFIED: this hsc2hs path/layout on the osx-arm64 conda ghc
printf '#!/bin/sh\nexec "%s/lib/ghc-9.2.8/bin/hsc2hs-ghc-9.2.8" --template="%s/lib/ghc-9.2.8/lib/template-hsc.h" "$@" -I"%s/include/"\n' \
  "$CP" "$CP" "$CP" > "$WORK/bootbin/hsc2hs"
chmod +x "$WORK/bootbin/hsc2hs"

"$CABAL" v2-build -j"$HJ" --with-ghc="$BOOT_GHC" --with-gcc="$NATIVE_CC" \
  --with-hsc2hs="$WORK/bootbin/hsc2hs" \
  --with-ar="$NATIVE_AR" --with-ld="$NATIVE_LD" \
  --ghc-options="-optl-L$CP/lib -optl-Wl,-rpath,$CP/lib" hadrian 2>&1 | tee "$LOGS/cabal-hadrian.log"

out="$(find "$SRC/hadrian/dist-newstyle/build" -name hadrian -type f | head -1)"
[ -x "$out" ] || { echo "hadrian binary not found"; exit 1; }
echo "$out" > "$WORK/hadrian.path"
echo "hadrian: $out"
