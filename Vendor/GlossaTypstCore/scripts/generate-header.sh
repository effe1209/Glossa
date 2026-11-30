#!/usr/bin/env bash
# Regenerates include/glossa_typst_core.h from src/ffi.rs with cbindgen.
#
#   ./scripts/generate-header.sh          write the header
#   ./scripts/generate-header.sh --check  fail if the header on disk is out of date
#
# Needs cbindgen on PATH (`cargo install cbindgen --locked`).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
export RUSTUP_AUTO_INSTALL=0   # cbindgen runs cargo; it must never install a toolchain
command -v cbindgen >/dev/null || { echo "error: cbindgen not found (cargo install cbindgen --locked)" >&2; exit 1; }

OUT="include/glossa_typst_core.h"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
cbindgen --config cbindgen.toml --crate glossa-typst-core --output "$TMP" 2>/dev/null

if [ "${1:-}" = "--check" ]; then
  diff -u "$OUT" "$TMP" >/dev/null || { echo "error: $OUT is out of date; run scripts/generate-header.sh" >&2; exit 1; }
  echo "header is up to date"
else
  mv "$TMP" "$OUT"
  trap - EXIT
  echo "wrote $OUT"
fi
