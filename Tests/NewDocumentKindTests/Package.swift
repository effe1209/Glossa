// swift-tools-version:5.9
// Tests for the list of blank documents the start screen, the split chooser and File ▸ New share. Run with
// `swift test` in this directory. The source is a symlink to the app's own file.
import PackageDescription

let package = Package(
    name: "NewDocumentKind",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "NewDocumentKind", path: "Sources/NewDocumentKind"),
        .testTarget(name: "NewDocumentKindTests", dependencies: ["NewDocumentKind"], path: "Tests/NewDocumentKindTests"),
    ]
)
