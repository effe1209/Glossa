// swift-tools-version:5.9
// Tests for the Typst tab content's TabDocument behavior (dirty, Save and Save As, the quit-time save,
// restore bookmark, teardown) on real files. Run with `swift test` in this directory.
// The sources are symlinks to the app's own files; Shims.swift stands in for the app types they refer
// to (the TabDocument protocol and what its quit-save context carries, the undo mirror), and a test
// compares the shim protocol with the real one so a change to the contract cannot go unnoticed.
import PackageDescription

let package = Package(
    name: "TypstContent",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TypstContent", path: "Sources/TypstContent"),
        .testTarget(name: "TypstContentTests", dependencies: ["TypstContent"], path: "Tests/TypstContentTests"),
    ]
)
