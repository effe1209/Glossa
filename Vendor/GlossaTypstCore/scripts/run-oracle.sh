#!/usr/bin/env bash
# Runs the oracle: the same projects compiled by the real Typst CLI and by this crate, compared
# (see tests/oracle.rs). Needs the CLI at exactly the version the crate is built on.
#
#   scripts/run-oracle.sh [path-to-typst]      (or set GLOSSA_TYPST_ORACLE)
#
# It never installs anything. If there is no matching CLI it says how to build one, outside the
# repository:
#   cargo install typst-cli --version 0.15.1 --locked --root <some folder>
#   (then use <some folder>/bin/typst)
# GLOSSA_ORACLE_DUMP=<folder> keeps the two PDFs of every fixture that differs.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
source "$ROOT/scripts/toolchain.sh"   # RUSTUP_AUTO_INSTALL=0: cargo never installs a toolchain here
rust_toolchain_require 0 || exit 1

pinned=$(sed -n 's/^typst = "=\(.*\)"/\1/p' Cargo.toml)
cli="${1:-${GLOSSA_TYPST_ORACLE:-$(command -v typst || true)}}"
if [[ -z "$cli" ]] || ! "$cli" --version 2>/dev/null | grep -q "^typst $pinned"; then
  echo "error: no Typst CLI $pinned found (tried: ${cli:-none}; it reports: $("$cli" --version 2>/dev/null || echo nothing))." >&2
  echo "Build one outside the repository: cargo install typst-cli --version $pinned --locked --root <folder>" >&2
  exit 2
fi
GLOSSA_TYPST_ORACLE="$cli" cargo test --locked --test oracle -- --include-ignored --nocapture
