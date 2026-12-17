#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

fail=0
for p in "${PROBE_LIBS[@]}"; do
  if [ ! -f "$SRC/libraries/$p/configure" ]; then
    echo "SKIPPED: $p has no configure script"
    continue
  fi
  log="$WORK/libcfg/$p/config.log"
  if [ ! -f "$log" ]; then
    echo "FAIL: $p has a configure script but no $log"; fail=1; continue
  fi
  if grep -qF 'checking whether we are cross compiling... yes' "$log"; then
    echo "OK: $p cross compiling"
  else
    echo "FAIL: $p config.log not cross"; fail=1
  fi
  if grep -qF -e 'conftest.exe: cannot execute' -e 'Exec format error' "$log"; then
    echo "FAIL: $p config.log ran a target binary"; fail=1
  fi
done
[ -f "$SRC/_build/stage1/rts/setup-config" ] || { echo "FAIL: rts setup-config missing"; fail=1; }
[ "$fail" = 0 ]
