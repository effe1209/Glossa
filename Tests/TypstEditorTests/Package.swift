// swift-tools-version:5.9
// Tests for the Typst source editor's AppKit half on a real NSTextView: typing reaches the buffer, undo
// and redo go through the buffer's own manager, outside changes reach the view, and reveal(line:) lands.
// Run with `swift test` in this directory. The sources are symlinks to the app's own files; Shims.swift
// stands in for the two app types they mention (the undo mirror, the reveal request).
import PackageDescription

let package = Package(
    name: "TypstEditor",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TypstEditor", path: "Sources/TypstEditor"),
        .testTarget(name: "TypstEditorTests", dependencies: ["TypstEditor"], path: "Tests/TypstEditorTests"),
    ]
)
