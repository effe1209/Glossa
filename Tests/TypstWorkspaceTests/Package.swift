// swift-tools-version:5.9
// Tests for the Typst project folder: which file of a folder is the one to compile (`TypstMainFileResolver`), on real
// folders of eight shapes. Run with `swift test` in this directory. The sources are symlinks to the app's own files.
import PackageDescription

let package = Package(
    name: "TypstWorkspace",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TypstWorkspace", path: "Sources/TypstWorkspace"),
        .testTarget(name: "TypstWorkspaceTests", dependencies: ["TypstWorkspace"], path: "Tests/TypstWorkspaceTests"),
    ]
)
