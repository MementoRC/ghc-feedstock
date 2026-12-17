#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"

out="${RUNNER_TEMP:-/tmp}/probe-logs"
mkdir -p "$out/config-logs"
[ -d "$LOGS" ] && cp -R "$LOGS/." "$out/" || true
if [ -d "$SRC" ]; then
  find "$SRC" -name config.log -not -path '*/dist-newstyle/*' | while IFS= read -r f; do
    rel="${f#"$SRC/"}"
    cp "$f" "$out/config-logs/$(printf '%s' "$rel" | tr '/' '_')"
  done
  find "$SRC/_build" -maxdepth 2 -name '*.log' -exec cp {} "$out/" \; 2>/dev/null || true
fi
ls -R "$out" | head -50
