#!/usr/bin/env bash
set -eo pipefail

fail=0
for w in wine wine64 wine-stable; do
  if command -v "$w" >/dev/null 2>&1; then echo "FAIL: $w on PATH: $(command -v "$w")"; fail=1; fi
done

if [ -d /proc/sys/fs/binfmt_misc ]; then
  ls /proc/sys/fs/binfmt_misc
  if ls /proc/sys/fs/binfmt_misc | grep -iE 'wine|^mz$|dos'; then
    echo "FAIL: wine/MZ binfmt entry registered"; fail=1
  fi
fi

[ "$fail" = 0 ] || exit 1
echo "OK: no wine, no wine binfmt"
