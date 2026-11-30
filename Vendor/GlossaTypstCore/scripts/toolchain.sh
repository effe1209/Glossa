# Sourced by the scripts in this folder (not run on its own): the one place that knows which Rust
# toolchain the project needs and how to check for it without changing anything.
#
# Rule: no script installs a toolchain, a target or anything else unless it was given
# --install-toolchain. By default every script only looks, and says what is missing.
#
# Why this needs care: rustup (1.29 at the time of writing) installs a missing toolchain by itself the
# moment `cargo`, `rustc` or even `rustup toolchain list` runs where rust-toolchain.toml asks for it, and
# also for an explicit `cargo +1.92.0`. Setting RUSTUP_AUTO_INSTALL=0 turns that off (checked: with it,
# a missing toolchain is an error, nothing is downloaded). Asking rustup from `/` also avoids reading
# rust-toolchain.toml. Both are done here, so a script that sources this file cannot install by accident.
#
# Provides: RUST_VERSION, RUST_TARGETS, ru (rustup from `/`), rust_toolchain_check, rust_toolchain_install.
# Needs ROOT (the package folder) to be set by the caller.

export RUSTUP_AUTO_INSTALL=0

RUST_VERSION="$(sed -n 's/^channel *= *"\(.*\)"/\1/p' "$ROOT/rust-toolchain.toml")"
RUST_TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
RUST_PROBLEMS=()

# Homebrew's rustup is keg-only: /opt/homebrew/bin has `rustup` but not the `cargo` and `rustc`
# proxies, which are in /opt/homebrew/opt/rustup/bin. Add that (and rustup.rs's ~/.cargo/bin) when the
# proxies are not on the PATH.
if ! command -v cargo >/dev/null || ! command -v rustc >/dev/null || ! command -v rustup >/dev/null; then
  export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"
fi

ru() { (cd / && rustup "$@"); }

# Fills RUST_PROBLEMS with what is missing, each with the command that fixes it. Changes nothing.
rust_toolchain_check() {
  RUST_PROBLEMS=()
  local tool
  for tool in xcodebuild lipo; do
    command -v "$tool" >/dev/null || RUST_PROBLEMS+=("$tool is missing: install Xcode (or: xcode-select --install)")
  done
  if ! command -v rustup >/dev/null; then
    RUST_PROBLEMS+=("rustup is missing: brew install rustup   (or https://rustup.rs)")
    return
  fi
  if ! ru toolchain list | grep -q "^$RUST_VERSION-"; then
    RUST_PROBLEMS+=("Rust $RUST_VERSION is not installed: rustup toolchain install $RUST_VERSION --profile minimal $(printf -- '-t %s ' "${RUST_TARGETS[@]}")  (or pass --install-toolchain)")
    return
  fi
  local installed target
  installed="$(ru +"$RUST_VERSION" target list --installed 2>/dev/null || true)"
  for target in "${RUST_TARGETS[@]}"; do
    grep -qx "$target" <<<"$installed" ||
      RUST_PROBLEMS+=("Rust target $target is missing for $RUST_VERSION: rustup +$RUST_VERSION target add $target  (or pass --install-toolchain)")
  done
  # The right toolchain being installed is not enough: an override (RUSTUP_TOOLCHAIN, a `rustup override`)
  # could still make the build use another one. Ask what would really run in this folder.
  local actual
  actual="$(cd "$ROOT" && rustc --version 2>/dev/null || true)"
  if [[ -z "$actual" ]]; then
    RUST_PROBLEMS+=("rustc did not run in this folder: is the rustup proxy on the PATH (/opt/homebrew/opt/rustup/bin or ~/.cargo/bin)?")
  elif [[ "$actual" != "rustc $RUST_VERSION "* ]]; then
    RUST_PROBLEMS+=("the rustc that would build here is '$actual', not $RUST_VERSION: an override is in effect (unset RUSTUP_TOOLCHAIN, or run 'rustup override unset' in this folder)")
  fi
}

# Installs what rust_toolchain_check found missing. Only ever called for --install-toolchain.
rust_toolchain_install() {
  command -v rustup >/dev/null || { echo "error: rustup itself is missing; install it first (brew install rustup)" >&2; return 1; }
  if ! ru toolchain list | grep -q "^$RUST_VERSION-"; then
    echo "==> installing Rust $RUST_VERSION (requested with --install-toolchain)"
    ru toolchain install "$RUST_VERSION" --profile minimal $(printf -- '-t %s ' "${RUST_TARGETS[@]}")
  fi
  local target
  for target in "${RUST_TARGETS[@]}"; do
    ru +"$RUST_VERSION" target list --installed | grep -qx "$target" || ru +"$RUST_VERSION" target add "$target"
  done
}

# rust_toolchain_require [install]: check; install if asked; otherwise stop with the list of problems.
rust_toolchain_require() {
  local install="${1:-0}"
  rust_toolchain_check
  if (( ${#RUST_PROBLEMS[@]} )) && [[ "$install" == 1 ]]; then
    rust_toolchain_install
    rust_toolchain_check
  fi
  if (( ${#RUST_PROBLEMS[@]} )); then
    echo "The Typst core cannot be built yet:" >&2
    printf '  - %s\n' "${RUST_PROBLEMS[@]}" >&2
    echo "Nothing was installed or changed. See Vendor/GlossaTypstCore/README.md." >&2
    return 1
  fi
}
