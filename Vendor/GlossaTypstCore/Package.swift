// swift-tools-version: 6.1
import Foundation
import PackageDescription

// The Typst core for Glossa: a Rust static library (built by scripts/build-xcframework.sh,
// never checked in) and the Swift wrapper that is the only code allowed to call it.
//
// Build the xcframework once, after a fresh checkout and whenever the Rust code changes:
//
//     Vendor/GlossaTypstCore/scripts/bootstrap.sh
//
// Without it Xcode and SwiftPM only say that "a local binary target does not contain a binary
// artifact"; this says what to do. The manifest is Swift code, so it can check.
let xcframework = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("GlossaTypstCore.xcframework")
if !FileManager.default.fileExists(atPath: xcframework.path) {
    fatalError("""

        GlossaTypstCore.xcframework is missing, so Glossa cannot be built yet.
        It is the Typst compiler (Rust), built once from source and never checked in.
        Run this in the repository, then build again:

            Vendor/GlossaTypstCore/scripts/bootstrap.sh

        It needs Rust 1.92.0 (rustup) and takes a few minutes. Details: Vendor/GlossaTypstCore/README.md
        """)
}

let package = Package(
    name: "GlossaTypstCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TypstCore", targets: ["TypstCore"])
    ],
    targets: [
        // The Rust core, its C header and module map. Imported as `GlossaTypstCore`.
        .binaryTarget(name: "GlossaTypstCore", path: "GlossaTypstCore.xcframework"),
        .target(
            name: "TypstCore",
            dependencies: ["GlossaTypstCore"],
            linkerSettings: [
                // Used by the core's TLS for package downloads (see M0 §6.1).
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
        .testTarget(name: "TypstCoreTests", dependencies: ["TypstCore"]),
    ]
)
