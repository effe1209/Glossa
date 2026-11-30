// swift-tools-version:5.9
// Tests for the Typst source buffer and its file writer: byte-faithful encoding round trips,
// dirty tracking, and the atomic, metadata-preserving write. Run with `swift test` in this directory.
// The sources are symlinks to the app's own files; Shims.swift stands in for the one app type they
// mention (the undo mirror).
import PackageDescription

let package = Package(
    name: "TypstBuffer",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TypstBuffer", path: "Sources/TypstBuffer"),
        .testTarget(name: "TypstBufferTests", dependencies: ["TypstBuffer"], path: "Tests/TypstBufferTests"),
    ]
)
