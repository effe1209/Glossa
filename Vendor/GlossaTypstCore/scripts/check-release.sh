#!/usr/bin/env bash
# The checks to run before a release (and fit for a CI job), for everything the Typst core adds. It
# only reads: it builds nothing, installs nothing and writes nothing.
#
#   scripts/check-release.sh [path/to/Glossa.app]
#
#   1. the Rust toolchain and the XCFramework: present, the pinned Rust version, up to date with src/
#      (scripts/bootstrap.sh --check)
#   2. ThirdPartyNotices.txt matches its inputs: Cargo.lock, the toolchain pin, Typst's LICENSE and NOTICE
#      and the generator (generate-third-party-notices.py --verify-inputs; quick, no cargo needed)
#   3. ThirdPartyNotices.txt is exactly what the generator writes now (--check; needs cargo and the crate
#      sources in the cargo registry, i.e. a machine that has built the core)
#   4. with an app path: the notices inside the built app are identical to the file in the repository
#
# Exit status 0 only if every step passed. A step that cannot run counts as failed, with the reason.
# This is not an Xcode build phase on purpose: a build phase runs in the build's script sandbox, needs
# python3 and (for step 3) the Rust registry, and would turn a stale notice into a failed build for
# everyone, at every build. It belongs in the release procedure and in CI.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="$(cd "$ROOT/../.." && pwd)"
APP="${1:-}"
failed=0
step() {
  local name="$1"; shift
  if "$@" >/tmp/check-release.$$ 2>&1; then
    echo "PASS  $name"
  else
    echo "FAIL  $name"; sed 's/^/        /' /tmp/check-release.$$; failed=1
  fi
  rm -f /tmp/check-release.$$
}

step "toolchain and XCFramework (bootstrap.sh --check)" "$ROOT/scripts/bootstrap.sh" --check
step "notices match their inputs (--verify-inputs)" python3 -I "$ROOT/scripts/generate-third-party-notices.py" --verify-inputs
step "notices are what the generator writes (--check)" python3 -I "$ROOT/scripts/generate-third-party-notices.py" --check
if [[ -n "$APP" ]]; then
  bundled="$APP/Contents/Resources/ThirdPartyNotices.txt"
  step "notices inside $(basename "$APP") equal the repository's" bash -c '[[ -f "$1" ]] || { echo "missing: $1"; exit 1; }; cmp "$1" "$2"' _ "$bundled" "$REPO/Glossa/Resources/ThirdPartyNotices.txt"
fi
exit $failed
