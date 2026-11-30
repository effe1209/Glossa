// swift-tools-version: 6.1
// Tests for the Typst source editor's AppKit half on a real NSTextView: typing reaches the buffer, undo
// and redo go through the buffer's own manager, outside changes reach the view, reveal(line:) lands, and
// the syntax highlighter colors the right text. Run with `swift test` in this directory, after building
// the Typst core once (see Vendor/GlossaTypstCore/README.md). The sources are symlinks to the app's own
// files; Shims.swift stands in for the two app types they mention (the undo mirror, the reveal request).
// The sources are written for the app's Swift 5 language mode, so the targets build in it.
import PackageDescription

let package = Package(
    name: "TypstEditor",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "GlossaTypstCore", path: "../../Vendor/GlossaTypstCore")
    ],
    targets: [
        .target(name: "TypstEditor",
                dependencies: [.product(name: "TypstCore", package: "GlossaTypstCore")],
                path: "Sources/TypstEditor",
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "TypstEditorTests",
                    dependencies: ["TypstEditor", .product(name: "TypstCore", package: "GlossaTypstCore")],
                    path: "Tests/TypstEditorTests",
                    swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
