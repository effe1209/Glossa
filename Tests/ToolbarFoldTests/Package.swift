// swift-tools-version:5.9
// Runs the pure toolbar fold and peek-zone rules without the app: `swift test` in this directory.
// The source is a symlink to the app's own file.
import PackageDescription

let package = Package(
    name: "ToolbarFold",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ToolbarFold", path: "Sources/ToolbarFold"),
        .testTarget(name: "ToolbarFoldTests", dependencies: ["ToolbarFold"], path: "Tests/ToolbarFoldTests"),
    ]
)
