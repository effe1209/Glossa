// swift-tools-version: 6.1
// Tests for the Typst services the app owns (compile scheduling, diagnostics). Run with
// `swift test` in this directory, after building the core once (see
// Vendor/GlossaTypstCore/README.md). The sources of `TypstServices` are symlinks to the app's
// own files, like the other test packages here; the Rust core they sit on is the local package.
// The core's own tests (world, fonts, offsets, ...) live in Vendor/GlossaTypstCore.
import PackageDescription

let package = Package(
    name: "TypstCoreTests",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "GlossaTypstCore", path: "../../Vendor/GlossaTypstCore")
    ],
    targets: [
        .target(
            name: "TypstServices",
            dependencies: [.product(name: "TypstCore", package: "GlossaTypstCore")],
            path: "Sources/TypstServices"
        ),
        .testTarget(
            name: "TypstCoreTests",
            dependencies: [
                "TypstServices",
                .product(name: "TypstCore", package: "GlossaTypstCore"),
            ],
            path: "Tests/TypstCoreTests"
        ),
    ]
)
