#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
setup_env

cd "$WORK/native-src/ghc-9.2.8"
export CC="$NATIVE_CC" CXX="$NATIVE_CXX"
# native configure: no --build/--host/--target
./configure --prefix="$WORK/native-prefix" --with-intree-gmp=no \
  --with-gmp-includes="$CP/include" --with-gmp-libraries="$CP/lib" \
  --with-curses-includes="$CP/include" --with-curses-libraries="$CP/lib" \
  || { tail -60 config.log; exit 1; }
[ -f mk/config.h ] || { echo "native configure produced no mk/config.h"; exit 1; }
cp mk/config.h "$WORK/config.stage0.h"
grep -qE '^#define SIZEOF_LONG 8$' "$WORK/config.stage0.h" || { echo "sanity: SIZEOF_LONG is not 8"; exit 1; }
if grep -qE '^#define HAVE_WINDOWS_H' "$WORK/config.stage0.h"; then
  echo "sanity: HAVE_WINDOWS_H defined in native config"; exit 1
fi
