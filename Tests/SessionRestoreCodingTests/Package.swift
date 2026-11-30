// swift-tools-version:5.9
// Tests for how a saved session is encoded and decoded (old JSON, the optional tab `kind`).
// Run with `swift test` in this directory. The sources are symlinks to the app's own files,
// plus one test-only shim for a notification name.
import PackageDescription

let package = Package(
    name: "SessionRestoreCoding",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SessionRestoreCoding", path: "Sources/SessionRestoreCoding"),
        .testTarget(name: "SessionRestoreCodingTests", dependencies: ["SessionRestoreCoding"], path: "Tests/SessionRestoreCodingTests"),
    ]
)
