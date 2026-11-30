# Third-Party Licenses

The complete app notice resource is
[`Glossa/Resources/ThirdPartyNotices.txt`](Glossa/Resources/ThirdPartyNotices.txt).
It contains the exact license texts from the vendored engine, the vendored
ZIPFoundation used by the EPUB reader, the dependency revisions recorded in
[`Package.resolved`](Glossa.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved),
and the Typst core described below.
This document records their origins; the resource carries the full notices.

## Components

| Component | Version / revision | License text included in the app resource |
|---|---|---|
| [MarkdownEngine](https://github.com/nodes-app/swift-markdown-engine) | Vendored base `faa7b04701ee25ccaa6858b8d57c3c1764775d4f`, with changes made by PageFlow and later by Glossa, which is derived from it | Full `Vendor/swift-markdown-engine/LICENSE` (Apache-2.0), including its copyright statement. The vendored snapshot has no separate `NOTICE` file. |
| [BeautifulMermaid](https://github.com/lukilabs/beautiful-mermaid-swift/tree/6a23a29e91af8f5b3e9fc09945332ca193bd69ec) | 1.0.4 / `6a23a29e91af8f5b3e9fc09945332ca193bd69ec` | Full MIT `LICENSE`, Copyright (c) 2026 Craft Docs. |
| [ElkSwift](https://github.com/lukilabs/elk-swift/tree/32f8042e3509a4819f00ff9cd46e829ec2b26da0) | 1.0.2 / `32f8042e3509a4819f00ff9cd46e829ec2b26da0` | Full EPL-2.0 `LICENSE`, upstream README acknowledgments, source-file copyright notices, and the corresponding source URL. |
| [SwiftMath](https://github.com/mgriebling/SwiftMath/tree/fa8244ed032f4a1ade4cb0571bf87d2f1a9fd2d7) | 1.7.3 / `fa8244ed032f4a1ade4cb0571bf87d2f1a9fd2d7` | Full MIT `LICENSE`, Copyright (c) 2023 Computer Inspirations. Font notices are retained separately as described below. |
| [HighlighterSwift](https://github.com/smittytone/HighlighterSwift/tree/fe7aae9c9b31d3b296fd3d2dd575e1a207bb29e0) | 3.1.0 / `fe7aae9c9b31d3b296fd3d2dd575e1a207bb29e0` | Full `LICENCE.md` (MIT and BSD-3-Clause), plus `Sources/Assets/LICENCE` for the bundled highlight.js version. Both retain the upstream copyright notices. |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation/tree/22787ffb59de99e5dc1fbfe80b19c97a904ad48d) | 0.9.20 / `22787ffb59de99e5dc1fbfe80b19c97a904ad48d`, vendored in `Vendor/ZIPFoundation` | Full MIT `LICENSE`, Copyright (c) 2017-2025 Thomas Zoechling. The package also copies the same text into its `ZIPFoundation_ZIPFoundation.bundle` resource. |
| [Typst](https://github.com/typst/typst) (the `typst*` crates, built into the Typst core) | 0.15.1 | Apache-2.0. `LICENSE` and `NOTICE` of tag `v0.15.1` reproduced unchanged (kept in `Vendor/GlossaTypstCore/licenses/typst-0.15.1/`; the published crates do not contain them) |
| Rust crates the Typst core is built from | 277 crates pinned by `Vendor/GlossaTypstCore/Cargo.lock` | Each crate's declared license and the license/notice files of its published source, 177 distinct texts, in the generated block of the app resource |
| Rust standard library (statically linked) | 1.92.0 | Its copyright notice from the toolchain (`COPYRIGHT-library.html`), converted to text, in the generated block |

## ElkSwift source availability

The corresponding source code for ElkSwift 1.0.2 is available under the
[Eclipse Public License 2.0](https://www.eclipse.org/legal/epl-2.0/) at the
[pinned upstream revision](https://github.com/lukilabs/elk-swift/tree/32f8042e3509a4819f00ff9cd46e829ec2b26da0).
The app resource includes this source-availability statement alongside the full
license and upstream notices.

## Typst core (Vendor/GlossaTypstCore)

Glossa links the Typst compiler as a static library written in Rust, built from source into
`Vendor/GlossaTypstCore/GlossaTypstCore.xcframework` (never checked in). The notices for it are a block in
`Glossa/Resources/ThirdPartyNotices.txt`, between the lines `######## BEGIN GlossaTypstCore … ########` and
`######## END GlossaTypstCore ########`. **That block is generated; do not edit it by hand.**

- **Source of the list.** The crates reachable from `glossa-typst-core` through normal dependencies for
  `aarch64-apple-darwin` and `x86_64-apple-darwin` (`cargo metadata`), without proc-macro crates (they run at
  build time and are not linked). The linker can drop code nothing uses, so the list is a superset of what is in
  the binary: it never omits a crate that is.
- **Completeness check.** The symbols of the built static library were compared with the list: every
  crate that appears in them is in the list, apart from the Rust standard library and the crates it is built
  from, which have their own section. A crate can be in the list and have no symbols of its own (inlined code or
  data-only crates), which is why the list is not narrowed by this check.
- **Typst's own text.** `typst-assets` and `hayagriva` ship `LICENSE`/`NOTICE` files that cover the bundled
  fonts (Libertinus Serif, New Computer Modern, DejaVu Sans Mono, the Foxit standard fonts), ICC profiles, HTML
  and MathML data and the CSL styles and locales; they are reproduced with the other crate texts.
- **Which license is relied on (project policy, pending legal confirmation).** Glossa is Apache-2.0. Where a
  crate's manifest offers a choice (`A OR B`), the generated list records the one Glossa relies on by a fixed rule:
  Apache-2.0 if offered, otherwise MIT, then BSD-3-Clause, BSD-2-Clause, Zlib, ISC, Unicode-3.0, 0BSD, Unlicense,
  CC0-1.0, BSL-1.0; `A AND B` means both apply. Result for the 277 crates: Apache-2.0 200, MIT 40, Unicode-3.0 24,
  Apache-2.0 AND Unicode-3.0 3, BSD-2-Clause 3, Zlib 3, BSD-3-Clause 2, 0BSD 1 (`roman-numerals-rs`, from
  `0BSD OR CC0-1.0`), MPL-2.0 1 (`option-ext`, the only option it has). The rule is in `ELECTION_ORDER` in the
  generator and was tested on every expression that occurs. It is a documented choice, not a legal opinion.
- **MPL-2.0 source availability.** `option-ext` 0.2.0 is under the Mozilla Public License 2.0 and is not
  modified; its source is at <https://github.com/soc/option-ext> and <https://crates.io/crates/option-ext/0.2.0>.
- **The nine crates with no license file of their own in the published package** (`glidesort`, `krilla`,
  `krilla-svg`, `roman-numerals-rs`, `wasmi`, `wasmi_collections`, `wasmi_core`, `wasmi_ir`, `wasmparser`). The
  `typst*` crates are covered by the Typst `LICENSE` and `NOTICE`. For eight of the nine the official files of the
  upstream repository, at the exact commit recorded in each crate's `.cargo_vcs_info.json`, were downloaded on
  30 November 2026 (with the maintainer's approval) and are kept unchanged, each folder with a `SOURCE.txt` giving
  repository, full commit, URLs and sha256, in `Vendor/GlossaTypstCore/licenses/upstream/`; the generator prints
  them in the notices, marked as upstream texts:

  | Crate(s) | Upstream commit | Files kept |
  |---|---|---|
  | `krilla` 0.8.2, `krilla-svg` 0.8.1 | `LaurenzV/krilla@3ffdf0588cf9` | `LICENSE_APACHE`, `LICENSE_MIT`, `NOTICE.md` (see the finding on `NOTICE.md` below) |
  | `roman-numerals-rs` 3.1.0 | `AA-Turner/roman-numerals@ec81337f99d8` | `LICENCE.rst` |
  | `wasmi`, `wasmi_collections`, `wasmi_core`, `wasmi_ir` 1.1.0 | `wasmi-labs/wasmi@8273dfb09d49` | `LICENSE-APACHE`, `LICENSE-MIT` |
  | `wasmparser` 0.239.0 | `bytecodealliance/wasm-tools@35f8671bce74` | `LICENSE-APACHE`, `LICENSE-Apache-2.0_WITH_LLVM-exception`, `LICENSE-MIT` |
  | `glidesort` 0.1.2 | `orlp/glidesort@c4df9518ec23` | **none exist.** The repository has no license file; its README says "dual-licensed under the Apache License, Version 2.0 and the MIT license", as does the manifest. No copyright holder is stated for the MIT text. It is listed in the notices with what its manifest declares, and no text is made up for it |

  Upstream license files are the project's own statement of the terms, but they are from the repository, not from the
  package that was published; whether that is enough for any given obligation is part of the legal assessment below.
- **`hypher` hyphenation patterns (findings, read from upstream `typst/hypher@d81cc506416b`, the version in
  `Cargo.lock`).** All 48 pattern tries are physically in the built static library (each trie's bytes were found in
  `libglossa_typst_core.a`). The crate's README says its code is MIT OR Apache-2.0, that `patterns/` "are subject
  to the individual licenses stated therein" and that it "includes only patterns that are available under permissive
  licenses (LPPL, MPL, MIT, BSD-3)". The headers of the upstream pattern files state, per language:
  LPPL (af, ca, da, el-monoton, hr, is, it, ka, kmr, mn, nl, ru, sh-cyrl, sl, sv, tr, uk), MIT (as, be, bn,
  cs-sojka, de-1996, es, et, fi-x-school, fr, gu, hi, kn, la, lt, ml, mr, or, pa, pl, sq, ta, te, tk), BSD-3-Clause (pt;
  bg has its own BSD-like text, "seems equivalent to 3-clause BSD" in its header), Unlicense (gl), plain permissive
  grants in the file's own words (en-us, no, sa), and two that are **not** on that list:
  **`hyph-sk` (Slovak) is GPL, version 2 or later, with no alternative**, and `hyph-hu` (Hungarian) is offered under
  MPL 1.1, GPL 2.0 or LGPL 2.1 "at your option". The upstream headers are the only license texts available for these
  files; the published crate contains only the compiled tries. The leading comment block of each of the 48 pattern
  files was downloaded unchanged into `Vendor/GlossaTypstCore/licenses/upstream/hypher-0.1.8-pattern-headers/` and is printed in
  the notices; the full texts of the licenses they name by link (LPPL, GPL, MPL 1.1, LGPL and others) are not reproduced.
- **`krilla` and code adapted from `resvg` (MPL).** Upstream `NOTICE.md` says parts of krilla were taken or adapted
  from other projects, among them `resvg` ("available under the MPL license": the contents of `content_draw_path`
  and the resvg test suite), and from `typst`, `svg2pdf` and `vello` (Apache-2.0). The published crate does not
  include that file.
- **Points that need a legal assessment (not decided here).**
  1. The Slovak hyphenation patterns (GPL-2.0-or-later) are compiled into the library that is linked into the app,
     against the crate README's statement that only permissive patterns are included. Whether and how that affects
     distributing Glossa under Apache-2.0 is a legal question. Technically the language set comes from Typst's own
     dependency on `hypher`; this project cannot switch a language off without changing Typst's dependency
     features or patching.
  2. Code adapted from `resvg` under the MPL inside `krilla` (a file-level copyleft license).
  3. The election policy above, and relying on Apache-2.0 for dual-licensed crates.
  4. `glidesort`: no license text and no copyright holder upstream, only declarations (the only crate with no text at all).
  5. The obligations of the other pattern licenses (LPPL, MPL 1.1, the plain grants) for embedded data.
- **Regenerating and checking.** Run `Vendor/GlossaTypstCore/scripts/generate-third-party-notices.py` (`--check`
  verifies without writing, `--verify-inputs` is a quick check against the recorded input hashes) whenever `Cargo.lock`, the pinned Rust toolchain or the Typst version changes. When Typst is
  upgraded, replace the files in `Vendor/GlossaTypstCore/licenses/` first. `Vendor/GlossaTypstCore/scripts/check-release.sh
  [Glossa.app]` runs the checks for a release (toolchain and XCFramework, input hashes, full `--check`, and, given a built
  app, that the bundled notices equal the file in the repository). It is deliberately not an Xcode build phase: that
  would run in the build's script sandbox, need python3 and the Rust registry, and make every build fail on a stale
  notice; it belongs in the release procedure and in CI.

## Font notices retained in SwiftMath resources

SwiftMath's package target copies `Sources/SwiftMath/mathFonts.bundle` in full.
That bundle retains these upstream notice files alongside the fonts:

- `LICENSE` — MIT, Copyright (c) 2013 MathChat.
- `GUST-FONT-LICENSE.txt` — GUST Font License text referencing LPPL 1.3c or later.
- `OFL.txt` — STIX copyright notices and SIL Open Font License 1.1.

These files are distinct from SwiftMath's root MIT license, which is included in
`ThirdPartyNotices.txt`. Preserve the whole font bundle when packaging the app.

## Resource packaging

`ThirdPartyNotices.txt` is under the PageFlow target's synchronized `PageFlow`
folder. Keep it in the app's Copy Bundle Resources inputs and confirm its presence
in the built application when validating a release. Package-root license files
are not assumed to become bundle resources automatically.

When a dependency pin or the vendored license/notice files change, copy the exact
updated texts into the resource and update this inventory (the Typst core block is
regenerated, see above). The app menu
exposes the bundled resource through **Third-Party Notices…**.
