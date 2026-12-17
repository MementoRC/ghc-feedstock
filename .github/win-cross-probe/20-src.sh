#!/usr/bin/env bash
# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
setup_env

PATCHES=(
  patches/make-alex-happy-optional.patch
  patches/update-hadrian-cabal-project.patch
  patches/rename-hp2ps-fp-for-aarch64.patch
  patches/skip-bindist-recache-crosscompile.patch
  patches/fix-genapply-cross-target-regs.patch
  patches/build-cross-stage2-programs.patch
  patches/9.2/force-system-gmp-windows.patch
  patches/9.2/add-ffi-include-dir-substitution.patch
  patches/9.2/fix-windows-thriomanager-include.patch
  patches/9.2/skip-mingw-detection-error.patch
  patches/9.2/fix-windows-pei386-format.patch
  patches/9.2/fix-hp2ps-utilities-stdlib.patch
  patches/9.2/fix-windows-ucrt-environ.patch
  patches/9.2/disable-testsuite-timeout-windows.patch
  patches/9.2/fix-hadrian-rts-gcc15-warnings.patch
  patches/9.2/fix-windows-consolehandler-labelthread.patch
)

url="https://downloads.haskell.org/~ghc/9.2.8/ghc-9.2.8-src.tar.xz"
sha="$(awk '/^ +sha256:/{print $2; exit}' "$RECIPE/recipe.yaml")"
[ -n "$sha" ] || { echo "no sha256 in recipe.yaml"; exit 1; }
f="$DL/ghc-9.2.8-src.tar.xz"
curl -fL --retry 3 -o "$f" "$url"
echo "$sha  $f" > "$DL/sha"
if command -v sha256sum >/dev/null; then sha256sum -c "$DL/sha"; else shasum -a 256 -c "$DL/sha"; fi

rm -rf "$SRC"
tar -xJf "$f" -C "$SRCROOT"
cd "$SRC"
for p in "${PATCHES[@]}"; do
  echo "== patch $p"
  patch -p1 --no-backup-if-mismatch -i "$PROBE/portable/$p" || { echo "PATCH FAILED: $p"; exit 1; }
done
echo "== portable ghc-9.2.8-win-cross-src.patch"
patch -p1 --no-backup-if-mismatch -i "$PROBE/portable/ghc-9.2.8-win-cross-src.patch"

# second pristine extraction for the native configure
rm -rf "$WORK/native-src"; mkdir -p "$WORK/native-src"
tar -xJf "$f" -C "$WORK/native-src"
