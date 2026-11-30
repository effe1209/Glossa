// swift-tools-version:5.9
// Tests for the by-extension document classification. Run with `swift test` in this directory.
// The sources are symlinks to the app's own files.
import PackageDescription

let package = Package(
    name: "DocumentKind",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DocumentKind", path: "Sources/DocumentKind"),
        .testTarget(name: "DocumentKindTests", dependencies: ["DocumentKind"], path: "Tests/DocumentKindTests"),
    ]
)
