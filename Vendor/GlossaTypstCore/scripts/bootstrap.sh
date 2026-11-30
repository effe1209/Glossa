#!/usr/bin/env bash
# One command to get from a fresh checkout to a buildable Glossa: it checks the tools the Typst
# core needs, then builds GlossaTypstCore.xcframework (scripts/build-xcframework.sh).
#
#   scripts/bootstrap.sh                      check, then build (a few minutes the first time)
#   scripts/bootstrap.sh --check              only check: tools, and whether the xcframework is
#                                             there and as new as the Rust sources. Builds nothing.
#   scripts/bootstrap.sh --install-toolchain  also install Rust 1.92.0 and both macOS targets with
#                                             rustup if they are missing (never done without the flag)
#
# It installs nothing by itself: without the flag it only looks, says what is missing and how to get it,
# and changes nothing. The checks live in scripts/toolchain.sh, shared with build-xcframework.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/toolchain.sh"
XCFRAMEWORK="$ROOT/GlossaTypstCore.xcframework"
check_only=0 install=0
for arg in "$@"; do
  case "$arg" in
    --check) check_only=1 ;;
    --install-toolchain) install=1 ;;
    -h|--help) sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg (see --help)" >&2; exit 2 ;;
  esac
done

if [[ $check_only == 1 && $install == 1 ]]; then echo "--check and --install-toolchain cannot be combined" >&2; exit 2; fi
if [[ $check_only == 1 ]]; then
  rust_toolchain_require 0 || exit 1
else
  rust_toolchain_require "$install" || exit 1
fi
echo "tools ok: Rust $RUST_VERSION with both macOS targets, Xcode command line tools"

if [[ $check_only == 1 ]]; then
  if [[ ! -d "$XCFRAMEWORK" ]]; then
    echo "GlossaTypstCore.xcframework is missing: run scripts/bootstrap.sh" >&2; exit 1
  fi
  newer="$(find src Cargo.toml Cargo.lock include rust-toolchain.toml -type f -newer "$XCFRAMEWORK" 2>/dev/null | head -3)"
  if [[ -n "$newer" ]]; then
    echo "GlossaTypstCore.xcframework is older than the Rust sources; rebuild with scripts/bootstrap.sh. Newer:" >&2
    echo "$newer" | sed 's/^/  /' >&2
    exit 1
  fi
  echo "GlossaTypstCore.xcframework is present and up to date"
  exit 0
fi

./scripts/build-xcframework.sh
echo "Done. Build Glossa as usual (Xcode, or xcodebuild -project Glossa.xcodeproj ...)."
