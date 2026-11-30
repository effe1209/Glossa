#!/usr/bin/env bash
# Builds GlossaTypstCore.xcframework: the Typst core as a universal (arm64 + x86_64) static
# library with its C header and module map, ready for Package.swift's binary target.
#
#   ./scripts/build-xcframework.sh [--install-toolchain]
#
# The xcframework is never versioned (it is ~116 MB; see .gitignore): everyone builds it
# from source (scripts/bootstrap.sh is the usual entry point and checks the tools first). It needs
# Rust 1.92.0 with both macOS targets (rust-toolchain.toml) and Xcode's command line tools (lipo,
# xcodebuild). It never installs a toolchain by itself: it checks (scripts/toolchain.sh), says what
# is missing and stops, unless --install-toolchain is given.
#
# Optional environment:
#   XCFRAMEWORK_OUT   where to write it (default: ./GlossaTypstCore.xcframework, which is
#                     where Package.swift looks for it)
#   STAGE_DIR         scratch folder for the universal library (default: ./build)
#   CARGO_TARGET_DIR  where cargo builds (default: ./target)
#   MACOSX_DEPLOYMENT_TARGET  the oldest macOS to support, default 15.0, Glossa's own
#                     (read here, then removed from cargo's environment: see below)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

install=0
for arg in "$@"; do
  case "$arg" in
    --install-toolchain) install=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done
source "$ROOT/scripts/toolchain.sh"   # also sets RUSTUP_AUTO_INSTALL=0 for every cargo call below
rust_toolchain_require "$install" || exit 1

# The oldest macOS the library may run on: Glossa's own deployment target. It is given to the
# C code the build compiles for the *target* only (CFLAGS_<target>), not as
# MACOSX_DEPLOYMENT_TARGET: that variable would also reach the proc-macro libraries cargo builds
# for this machine, and the linker then lays them out in a way dyld refuses to load on
# macOS 27 ("mis-aligned LINKEDIT"), so the build fails. Without a minimum the linker warns
# that the C objects are for a newer macOS than the app targets.
MIN_MACOS="${MACOSX_DEPLOYMENT_TARGET:-15.0}"
unset MACOSX_DEPLOYMENT_TARGET
export CFLAGS_aarch64_apple_darwin="-mmacosx-version-min=$MIN_MACOS"
export CFLAGS_x86_64_apple_darwin="-mmacosx-version-min=$MIN_MACOS"

TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
LIB=libglossa_typst_core.a
OUT="${XCFRAMEWORK_OUT:-$ROOT/GlossaTypstCore.xcframework}"
STAGE="${STAGE_DIR:-$ROOT/build}"
CARGO_OUT="${CARGO_TARGET_DIR:-$ROOT/target}"

# The checked-in header must be the one the code generates, or the app would be built
# against an interface the library does not have.
if command -v cbindgen >/dev/null; then
  ./scripts/generate-header.sh --check
else
  echo "note: cbindgen not found, so the header was not checked against src/ffi.rs" >&2
fi

for target in "${TARGETS[@]}"; do
  echo "==> cargo rustc --release --target $target"
  # Only a staticlib: also asking for an rlib keeps the optimizer from trimming the archive
  # (255 MB instead of 56 MB), which is why Cargo.toml lists both and this does not.
  cargo rustc --release --locked --lib --crate-type staticlib --target "$target"
done

echo "==> lipo"
rm -rf "$STAGE/universal"
mkdir -p "$STAGE/universal"
lipo -create $(for t in "${TARGETS[@]}"; do echo "$CARGO_OUT/$t/release/$LIB"; done) -output "$STAGE/universal/$LIB"
lipo -info "$STAGE/universal/$LIB"

echo "==> xcframework"
rm -rf "$OUT"
xcodebuild -create-xcframework -library "$STAGE/universal/$LIB" -headers "$ROOT/include" -output "$OUT"
echo "OK: $OUT ($(du -sh "$OUT" | cut -f1))"
