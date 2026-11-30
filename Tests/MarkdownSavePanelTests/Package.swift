// swift-tools-version:5.9
// Tests for the Save-As file-name rules. Run with `swift test` in this directory.
// The sources are symlinks to the app's own files; no panel is ever shown.
import PackageDescription

let package = Package(
    name: "MarkdownSavePanel",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MarkdownSavePanel", path: "Sources/MarkdownSavePanel"),
        .testTarget(name: "MarkdownSavePanelTests", dependencies: ["MarkdownSavePanel"], path: "Tests/MarkdownSavePanelTests"),
    ]
)
