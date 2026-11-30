// swift-tools-version: 6.1
// Tests for the Typst tab content's TabDocument behavior (dirty, Save and Save As, the quit-time save,
// restore bookmark, teardown) and the diagnostics it holds, on real files. Run with `swift test` in this
// directory, after building the core once (see Vendor/GlossaTypstCore/README.md).
// The sources are symlinks to the app's own files; Shims.swift stands in for the app types they refer
// to (the TabDocument protocol and what its quit-save context carries, the undo mirror), and a test
// compares the shim protocol with the real one so a change to the contract cannot go unnoticed.
// The sources are written for the app's Swift 5 language mode, so the targets build in it.
import PackageDescription

let package = Package(
    name: "TypstContent",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "GlossaTypstCore", path: "../../Vendor/GlossaTypstCore")
    ],
    targets: [
        .target(name: "TypstContent",
                dependencies: [.product(name: "TypstCore", package: "GlossaTypstCore")],
                path: "Sources/TypstContent",
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "TypstContentTests",
                    dependencies: ["TypstContent", .product(name: "TypstCore", package: "GlossaTypstCore")],
                    path: "Tests/TypstContentTests",
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
