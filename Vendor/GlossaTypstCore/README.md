# GlossaTypstCore

Glossa's Typst compiler: Typst 0.15.1 as a Rust static library with a small C interface, and the Swift
wrapper (`TypstCore`) that is the only code allowed to call it. The design is in
`docs/typst/M0-spike.md` (the decision) and `docs/typst/M2-riepilogo.md` (what was built).

## Getting it to build (fresh checkout)

The Rust library is built **from source** into `GlossaTypstCore.xcframework`, a universal
(arm64 + x86_64) static library of about 115 MB that is **never checked in** (see `.gitignore`). Glossa links
it, so every build of Glossa needs it, whether or not you use Typst.

```bash
Vendor/GlossaTypstCore/scripts/bootstrap.sh
```

It checks the tools, says exactly what is missing, then builds. By default it only looks: it installs
nothing and changes nothing on your machine unless you pass `--install-toolchain` (the same holds for
`build-xcframework.sh`; the shared checks are in `scripts/toolchain.sh`, which also sets
`RUSTUP_AUTO_INSTALL=0` because rustup would otherwise install a missing toolchain by itself). `--check` only checks (tools, and whether the xcframework exists and is as new as the
Rust sources) and builds nothing.

| Needed | How |
|---|---|
| Xcode command line tools (`xcodebuild`, `lipo`) | `xcode-select --install`, or Xcode |
| Rust **1.92.0** with the `aarch64-apple-darwin` and `x86_64-apple-darwin` targets | `brew install rustup` (or <https://rustup.rs>), then `scripts/bootstrap.sh --install-toolchain`. `rust-toolchain.toml` pins the version so everyone builds the same |
| `cbindgen` (optional) | if present, the checked-in C header is verified against the Rust source |

The first build takes several minutes and fills `target/` (several GB, ignored by git, safe to delete). Run
the script again only after the Rust code (`src/`, `Cargo.*`, `include/`) changes.

If the xcframework is missing, Xcode, `xcodebuild` and `swift build` stop while loading `Package.swift`
with a message that names the script; nothing builds half-way.

### Why Rust is needed to build Glossa, and what else could be done

Compiling Typst inside the app (rather than shipping the `typst` command line tool) is what lets it read the
project folder the user chose in the sandbox and report diagnostics as data (ADR-T01). The cost is that
the compiler is native code that has to be built. This setup keeps that cost to one command, run once, and
keeps Xcode free of build scripts (a script phase is awkward under `ENABLE_USER_SCRIPT_SANDBOXING`).

The alternatives, none adopted yet:

- **A prebuilt xcframework downloaded instead of built** (a release asset with a checksum, either a SwiftPM
  `binaryTarget(url:checksum:)` or a script that fetches it). People who only compile the app would not need Rust.
  It needs a place to publish a ~115 MB artifact per Rust change and a release process; worth doing once there are
  releases. Until then building from source is the one path that needs nothing hosted.
- **Making the Typst package optional in the Xcode project** (a separate scheme or configuration without it).
  Not possible cleanly: the app target would need conditional code around every use, and a package
  that is linked in one configuration and not another is fragile.

### Continuous integration

The repository has no CI configuration today. A CI job that builds Glossa must run `bootstrap.sh`
(with `--install-toolchain` on a clean runner) before `xcodebuild`, and should cache
`Vendor/GlossaTypstCore/GlossaTypstCore.xcframework` and `target/` keyed on `Cargo.lock`, `rust-toolchain.toml`
and `src/**`. Jobs that only run the older `Tests/*` packages (which do not link Typst) are unaffected.

## Licenses

The notices for Typst and the Rust crates linked into the app are a generated block of
`Glossa/Resources/ThirdPartyNotices.txt`. Regenerate it with `scripts/generate-third-party-notices.py`
(`--check` only verifies, `--verify-inputs` is a quick check) whenever `Cargo.lock`, the Rust toolchain or the Typst version changes. Typst's own
`LICENSE` and `NOTICE` are kept in `licenses/typst-<version>/` because the published crates do not carry them; the
official license files of crates that publish none, and the license headers of hypher's pattern files, are kept
unchanged in `licenses/upstream/` (each folder says where from, at which commit, with sha256).
See `THIRD-PARTY-LICENSES.md` for what the block covers, which license is relied on for dual-licensed crates, and what
still needs a legal assessment. Before a release run `scripts/check-release.sh [Glossa.app]` (read-only).

## Tests

| What | Command |
|---|---|
| Rust core (world, fonts, packages, diagnostics, highlight, jump, ABI) | `cargo test --locked` here |
| Swift wrapper and `TextOffsets` | `swift test` here (xcframework needed) |
| The app's Typst services (compile scheduling, diagnostics) | `cd Tests/TypstCoreTests && swift test` (xcframework needed) |
| Oracle against the real Typst CLI 0.15.1 | `scripts/run-oracle.sh [path-to-typst]` (see `tests/oracle.rs`) |

## Layout

```
src/            Rust: world, fonts, packages, diagnostics, highlight, jump, json, ffi
include/        C header (generated by cbindgen) and module map
Sources/TypstCore/   Swift wrapper; Package.swift
scripts/        bootstrap.sh, build-xcframework.sh, toolchain.sh (shared checks), generate-header.sh,
                generate-third-party-notices.py, check-release.sh, run-oracle.sh
licenses/       Typst's LICENSE and NOTICE for the pinned version; licenses/upstream/: upstream license texts
tests/          Rust integration tests, snapshots, the oracle
```

The services built on top (`TypstCompileService`, `TypstDiagnosticsStore`) are part of the app, in
`Glossa/Typst/Services/`.
