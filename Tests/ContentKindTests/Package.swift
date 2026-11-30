// swift-tools-version:5.9
// Tests for the tab content kinds and their icons. Run with `swift test` in this directory.
// The source is a symlink to the app's own MarkdownChrome.swift; Shims.swift stands in for the
// three shortcut types that file mentions but these tests never use.
import PackageDescription

let package = Package(
    name: "ContentKind",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ContentKind", path: "Sources/ContentKind"),
        .testTarget(name: "ContentKindTests", dependencies: ["ContentKind"], path: "Tests/ContentKindTests"),
    ]
)
