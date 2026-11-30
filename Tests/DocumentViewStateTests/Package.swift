// swift-tools-version:5.9
// Tests for what a Typst file remembers across launches: its cursor, preview place and layout go through
// `DocumentViewState` and `DocumentStateStore`, alongside the records of other documents, which they leave
// alone. Run with `swift test` in this directory. The sources are symlinks to the app's own files;
// Shims.swift stands in for the one type the state mentions (an EPUB's reader state).
import PackageDescription

let package = Package(
    name: "DocumentViewState",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DocumentViewState", path: "Sources/DocumentViewState"),
        .testTarget(name: "DocumentViewStateTests", dependencies: ["DocumentViewState"], path: "Tests/DocumentViewStateTests"),
    ]
)
