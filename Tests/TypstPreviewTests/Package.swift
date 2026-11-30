// swift-tools-version:5.9
// Tests for the Typst preview coordinator driving the real StablePDFView: the last valid document stays
// on a failed compile, results are ordered by generation, and a new document lands where the reader was.
// Run with `swift test` in this directory. The sources are symlinks to the app's own files; Shims.swift
// stands in for the app types the PDF view mentions.
import PackageDescription

let package = Package(
    name: "TypstPreview",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TypstPreview", path: "Sources/TypstPreview"),
        .testTarget(name: "TypstPreviewTests", dependencies: ["TypstPreview"], path: "Tests/TypstPreviewTests"),
    ]
)
