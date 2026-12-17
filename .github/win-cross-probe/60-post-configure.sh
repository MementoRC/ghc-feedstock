#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
setup_env

zinc="$BP/lib/zig/libc/include/any-windows-any"
[ -d "$zinc" ] || { echo "missing $zinc" >&2; exit 1; }
echo "zig mingw include: $zinc"

CP="$BP" WINHOST="$WINHOST" WRAP_BIN="$BIN" TARGET="$T" AUTORECONF="$BP/bin/autoreconf" \
  bash "$PROBE/portable/post-configure.sh" "$SRC" "$zinc" "$WORK/config.stage0.h"
