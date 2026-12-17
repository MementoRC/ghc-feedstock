#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

[ -f "$SRC/config.log" ] || { echo "FAIL: no $SRC/config.log"; exit 1; }
cross_ok "$SRC/config.log" || { echo "FAIL: top-level config.log is not cross_compiling=yes"; exit 1; }
echo "OK: top-level configure cross_compiling=yes"
