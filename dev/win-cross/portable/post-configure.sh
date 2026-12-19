#!/usr/bin/env bash
# post-configure.sh - generated / toolchain-dependent edits for the GHC 9.2.8 win-64 cross build.
# Run AFTER `./boot/configure` (cross_compiling=yes) and BEFORE hadrian. Idempotent; every edit is
# verified after it is applied. Snippets are taken verbatim from dev/win-cross/win-cross-ghc.sh.
#
# USAGE
#   CP=<native conda prefix> WINHOST=<win-64 prefix dir holding Library/{include,lib}> \
#   WRAP_BIN=<dir with <triple>-windres wrapper> \
#   bash post-configure.sh <SRC dir> <zig mingw include dir> <native config.stage0.h>
#
#   SRC                  ghc-9.2.8 tree (patched + configured)
#   zig mingw include    e.g. <zig env>/lib/zig/libc/include/any-windows-any
#   config.stage0.h      the mk/config.h produced by a NATIVE (no --target) ./configure of the same
#                        pristine tarball (see README.txt; prototype function ph_nativecfg)
# Env: CP (required), WINHOST (required), WRAP_BIN (required), TARGET (default x86_64-w64-mingw32),
#      AUTORECONF (default: command -v autoreconf)
set -eu

[ "$#" -eq 3 ] || { echo "usage: $0 <SRC> <zig-mingw-include-dir> <native-config.stage0.h>"; exit 2; }
SRC="$(cd "$1" && pwd)"; ZDIR="$2"; S0H="$3"
T="${TARGET:-x86_64-w64-mingw32}"
: "${CP:?CP (native conda prefix) required}" "${WINHOST:?WINHOST required}" "${WRAP_BIN:?WRAP_BIN required}"
AUTORECONF="${AUTORECONF:-$(command -v autoreconf || true)}"
[ -n "$AUTORECONF" ] || { echo "ERROR: autoreconf not found (set AUTORECONF)"; exit 1; }
[ -d "$SRC/hadrian" ] || { echo "ERROR: $SRC is not a ghc tree"; exit 1; }
[ -d "$ZDIR" ] || { echo "ERROR: zig mingw include dir not found: $ZDIR"; exit 1; }
[ -f "$S0H" ] || { echo "ERROR: config.stage0.h not found: $S0H"; exit 1; }
wl="$WINHOST/Library"
sc="$SRC/hadrian/cfg/system.config"
[ -f "$SRC/mk/config.h" ] || { echo "ERROR: $SRC/mk/config.h missing (run configure first)"; exit 1; }
[ -f "$sc" ] || { echo "ERROR: $sc missing (run configure first)"; exit 1; }

# ---- step 0: placeholder mingw trees (empty files cannot be carried by the unified diff)
for d in include lib bin share; do
  mkdir -p "$SRC/inplace/mingw/$d"; : > "$SRC/inplace/mingw/$d/__placeholder__"
  [ -f "$SRC/inplace/mingw/$d/__placeholder__" ] || { echo "CHECK FAIL: placeholder $d"; exit 1; }
done
echo "step0 OK: inplace/mingw placeholders"

# ---- step 1: HAS_VISIBILITY_HIDDEN (note 17)
perl -pi -e 's{^[ \t]*#[ \t]*define[ \t]+HAS_VISIBILITY_HIDDEN\b.*$}{/* #undef HAS_VISIBILITY_HIDDEN */}' "$SRC/mk/config.h"
if grep -qE '^[ \t]*#[ \t]*define[ \t]+HAS_VISIBILITY_HIDDEN' "$SRC/mk/config.h"; then
  echo "CHECK FAIL: HAS_VISIBILITY_HIDDEN still defined in mk/config.h"; exit 1
fi
echo "step1 OK: HAS_VISIBILITY_HIDDEN disabled in mk/config.h"

# ---- step 2: hadrian/cfg/system.config
# Keys absent from this GHC's system.config are no-ops in the prototype too (use-system-mingw,
# windows-toolchain-autoconf, windres, touchy.exe); they are reported, not fatal.
sc_set() { K="$1" V="$2" perl -pi -e 's#^(\Q$ENV{K}\E[ \t]*=).*#$1 $ENV{V}#' "$sc"; }
sc_prepend() { # guarded for idempotency
  K="$1" V="$2" perl -pi -e 's#^(\Q$ENV{K}\E[ \t]*=)# $1 $ENV{V}# unless index($_, $ENV{V}) >= 0' "$sc"
}
sc_check() { # <key> <expected substring> [optional]
  local line
  line="$(grep -E "^$1[ 	]*=" "$sc" | head -1 || true)"
  if [ -z "$line" ]; then
    if [ "${3:-}" = optional ]; then echo "  note: key '$1' absent in system.config (no-op, as in prototype)"; return 0; fi
    echo "CHECK FAIL: key '$1' missing in system.config"; exit 1
  fi
  case "$line" in *"$2"*) ;; *) echo "CHECK FAIL: $1 lacks '$2': $line"; exit 1;; esac
}
printf '#!/bin/sh\nexec "%s" "$@"\n' "$AUTORECONF" > "$SRC/autoreconf.sh"
chmod +x "$SRC/autoreconf.sh"
AR_SH="$SRC/autoreconf.sh" perl -pi -e 's#^(autoreconf[ \t]*=).*#$1 $ENV{AR_SH}#' "$sc"
sc_prepend conf-cc-args-stage0 "-I$CP/include"
sc_set conf-gcc-linker-args-stage0 "-Wl,-L$CP/lib -Wl,-rpath,$CP/lib"
sc_set conf-ld-linker-args-stage0 "-L$CP/lib -rpath $CP/lib"
perl -pi -e 's#\$\$topdir/bin/touchy\.exe#touch#' "$sc"
sc_set intree-gmp NO
sc_set use-system-ffi YES
sc_set use-system-mingw YES
sc_set windows-toolchain-autoconf NO
sc_set ffi-include-dir "$wl/include"; sc_set ffi-lib-dir "$wl/lib"
sc_set gmp-include-dir "$wl/include"; sc_set gmp-lib-dir "$wl/lib"
sc_set iconv-include-dir "$wl/include"; sc_set iconv-lib-dir "$wl/lib"
WR="$WRAP_BIN/$T-windres" perl -pi -e 's#^((?:settings-windres-command|windres)[ \t]*=[ \t]*).*#$1$ENV{WR}#' "$sc"
sc_check autoreconf "$SRC/autoreconf.sh"
sc_check conf-cc-args-stage0 "-I$CP/include"
sc_check conf-gcc-linker-args-stage0 "-rpath,$CP/lib"
sc_check conf-ld-linker-args-stage0 "-rpath $CP/lib"
sc_check intree-gmp NO
sc_check use-system-ffi YES
sc_check use-system-mingw YES optional
sc_check windows-toolchain-autoconf NO optional
sc_check ffi-include-dir "$wl/include"; sc_check ffi-lib-dir "$wl/lib"
sc_check gmp-include-dir "$wl/include"; sc_check gmp-lib-dir "$wl/lib"
sc_check iconv-include-dir "$wl/include"; sc_check iconv-lib-dir "$wl/lib"
sc_check settings-windres-command "$WRAP_BIN/$T-windres"
if grep -q 'topdir/bin/touchy\.exe' "$sc"; then echo "CHECK FAIL: touchy.exe still referenced"; exit 1; fi
echo "step2 OK: system.config edited and verified"

# ---- step 3: include-case lowercasing (note 21; python body verbatim from fix_include_case)
case_pass() {
  python3 -I - "$ZDIR" "$SRC" <<'PY'
import os, re, sys
zdir, src = sys.argv[1], sys.argv[2]
have = set()
for root, _, fs in os.walk(zdir):
    for n in fs:
        have.add(os.path.relpath(os.path.join(root, n), zdir).replace(os.sep, "/"))
local_names = set()  # lowercased basenames of every file in the GHC tree (any case)
for top in ("rts", "includes", "libraries", "_build/stage1/lib", "_build/stage1/rts"):
    for _r, _, fs in os.walk(os.path.join(src, top)):
        for n in fs:
            local_names.add(n.lower())
exts = (".c", ".h", ".hsc", ".cmm", ".hs", ".S")
pat = re.compile(r'^(\s*#\s*include\s*)<([^">]*)(>)')
for top in ("rts", "includes", "libraries"):
    for root, _, fs in os.walk(os.path.join(src, top)):
        for n in fs:
            if not n.endswith(exts):
                continue
            p = os.path.join(root, n)
            try:
                lines = open(p, encoding="latin-1", newline="").read().splitlines(True)
            except OSError:
                continue
            changed = False
            for i, ln in enumerate(lines):
                m = pat.match(ln)
                if not m:
                    continue
                x = m.group(2)
                low = x.lower()
                if low == x or x in have or low not in have or os.path.exists(os.path.join(root, x)):
                    continue
                if os.path.basename(low) in local_names:  # GHC-local header (any case): never touch
                    continue
                lines[i] = m.group(1) + "<" + low + m.group(3) + ln[m.end():]
                changed = True
            if changed:
                open(p, "w", encoding="latin-1", newline="").write("".join(lines))
                print("fix_include_case: rewrote %s" % p)
PY
}
case_pass
again="$(case_pass)"   # check: a second pass must change nothing
[ -z "$again" ] || { echo "CHECK FAIL: include-case not stable, second pass rewrote:"; echo "$again"; exit 1; }
echo "step3 OK: include-case lowercasing applied (second pass is a no-op)"

# ---- step 4: native-generated config.stage0.h (note 13)
cp "$S0H" "$SRC/mk/config.stage0.h"
cmp -s "$S0H" "$SRC/mk/config.stage0.h" || { echo "CHECK FAIL: copy differs"; exit 1; }
grep -qE '^#define SIZEOF_LONG 8$' "$SRC/mk/config.stage0.h" || { echo "CHECK FAIL: SIZEOF_LONG is not 8 (is this a native 64-bit config?)"; exit 1; }
if grep -qE '^#define HAVE_WINDOWS_H' "$SRC/mk/config.stage0.h"; then
  echo "CHECK FAIL: HAVE_WINDOWS_H defined in native config (was it generated with --target mingw?)"; exit 1
fi
echo "step4 OK: mk/config.stage0.h installed and sanity-checked"
echo "post-configure: ALL STEPS OK"
