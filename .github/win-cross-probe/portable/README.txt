GHC 9.2.8 win-64 cross (linux-64 host, zig cc) - reproducible SOURCE edits
Reproduces the source state of dev/win-cross/win-cross-ghc.sh without its /var/tmp work dir.

Files here
  ghc-9.2.8-win-cross-src.patch  pure source edits (9 files), apply with: patch -p1 (inside ghc-9.2.8/)
  post-configure.sh              generated/toolchain-dependent edits, idempotent, self-checking

Order of operations
  1. Pristine ghc-9.2.8-src.tar.xz (sha256 as in recipe/recipe.yaml); extract to ghc-9.2.8/
  2. The 16 recipe patches, in this order, patch -p1 (paths relative to recipe/):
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
  3. ghc-9.2.8-win-cross-src.patch (applies at default fuzz on top of step 2)
  4. ./boot/configure ... i.e. ./configure with cross_compiling=yes, --build=x86_64-unknown-linux-gnu
     --target=x86_64-w64-mingw32 and the wrapper toolchain env (see ph_configure in the prototype)
  5. post-configure.sh <SRC> <zig any-windows-any include dir> <native config.stage0.h>
       env: CP (native conda prefix), WINHOST (win-64 prefix with Library/), WRAP_BIN (dir with
       <triple>-windres wrapper), optional TARGET, AUTORECONF
       steps: inplace/mingw placeholders; mk/config.h HAS_VISIBILITY_HIDDEN off; hadrian/cfg/system.config
       edits; include-case lowercasing vs zig's mingw headers; install mk/config.stage0.h
  6. Build hadrian, then run it (prototype phases hadrian, stage1, stage2exe, ...)

Native config.stage0.h (needed by step 5 and by the patched hadrian Generate.hs)
  It is the mk/config.h of a NATIVE configure (no --build/--host/--target) of a second, pristine
  extraction of the same tarball. The prototype generates it in function ph_nativecfg:
    ./configure --prefix=<p> --with-intree-gmp=no --with-gmp-includes=$CP/include
      --with-gmp-libraries=$CP/lib --with-curses-includes=$CP/include --with-curses-libraries=$CP/lib
  with CC/CXX = native clang, then cp <native-src>/mk/config.h -> config.stage0.h.
  post-configure.sh checks SIZEOF_LONG is 8 and HAVE_WINDOWS_H is not defined.

Notes
  - Empty placeholder files (inplace/mingw/*/__placeholder__) cannot live in a unified diff; they are
    created by post-configure.sh step 0.
  - system.config keys use-system-mingw / windows-toolchain-autoconf do not exist in 9.2.8 (no-op in the
    prototype too); post-configure.sh reports them as notes.
