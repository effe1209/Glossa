import Foundation
import XCTest
@testable import TypstWorkspace

/// T6.6: what the explorer shows of a project folder, on real folders.
final class TypstFileTreeTests: XCTestCase {
    private var base: URL!
    private var root: URL { base.appendingPathComponent("project", isDirectory: true) }
    private var outside: URL { base.appendingPathComponent("outside", isDirectory: true) }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-tree-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    private func make(_ files: [String]) throws {
        for path in files {
            let url = root.appendingPathComponent(path)
            if path.hasSuffix("/") {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url)
            }
        }
    }

    private func names(_ directory: String = "") -> [String] {
        TypstFileTree.children(of: directory, in: root).map(\.name)
    }

    func testFoldersFirstThenFilesNaturalOrder() throws {
        try make(["b.typ", "a10.typ", "a2.typ", "zeta/", "alpha/"])
        XCTAssertEqual(names(), ["alpha", "zeta", "a2.typ", "a10.typ", "b.typ"])
    }

    func testHiddenFilesAndFoldersAreLeftOut() throws {
        try make([".git/config", ".DS_Store", "main.typ", "assets/.hidden.png", "assets/a.png"])
        XCTAssertEqual(names(), ["assets", "main.typ"])
        XCTAssertEqual(names("assets"), ["a.png"])
    }

    func testChildrenAreOfOneFolderOnly() throws {
        try make(["chapters/a.typ", "chapters/deep/b.typ", "main.typ"])
        XCTAssertEqual(names("chapters"), ["deep", "a.typ"])
        XCTAssertEqual(TypstFileTree.children(of: "chapters", in: root).map(\.path), ["chapters/deep", "chapters/a.typ"])
    }

    func testKindsByExtension() throws {
        try make(["a.typ", "b.PNG", "c.bib", "d.json", "e.ttf", "f.pdf", "g.md", "h.xyz", "dir/"])
        let kinds = Dictionary(uniqueKeysWithValues: TypstFileTree.children(of: "", in: root).map { ($0.name, $0.kind) })
        XCTAssertEqual(kinds["a.typ"], .typst)
        XCTAssertEqual(kinds["b.PNG"], .image)
        XCTAssertEqual(kinds["c.bib"], .bibliography)
        XCTAssertEqual(kinds["d.json"], .data)
        XCTAssertEqual(kinds["e.ttf"], .font)
        XCTAssertEqual(kinds["f.pdf"], .pdf)
        XCTAssertEqual(kinds["g.md"], .text)
        XCTAssertEqual(kinds["h.xyz"], .other)
        XCTAssertEqual(kinds["dir"], .folder)
    }

    func testEditableAndExpandable() throws {
        try make(["a.typ", "b.png", "dir/"])
        let nodes = Dictionary(uniqueKeysWithValues: TypstFileTree.children(of: "", in: root).map { ($0.name, $0) })
        XCTAssertTrue(nodes["a.typ"]!.isEditable)
        XCTAssertFalse(nodes["b.png"]!.isEditable)
        XCTAssertTrue(nodes["dir"]!.isExpandable)
        XCTAssertFalse(nodes["dir"]!.isEditable)
    }

    func testLinkToFolderInsideIsShownButNotEntered() throws {
        try make(["real/a.typ"])
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: root.appendingPathComponent("real"))
        let alias = try XCTUnwrap(TypstFileTree.children(of: "", in: root).first { $0.name == "alias" })
        XCTAssertEqual(alias.kind, .folder)
        XCTAssertEqual(alias.link, .inside)
        XCTAssertFalse(alias.isExpandable)
        // Asked for anyway, it gives nothing: a link back up the tree would otherwise never end.
        XCTAssertEqual(names("alias"), [])
    }

    func testLinkBackUpTheTreeIsNotAnEndlessWalk() throws {
        try make(["a/"])
        try fm.createSymbolicLink(at: root.appendingPathComponent("a/up"), withDestinationURL: root)
        let up = try XCTUnwrap(TypstFileTree.children(of: "a", in: root).first)
        XCTAssertEqual(up.link, .inside)
        XCTAssertFalse(up.isExpandable)
    }

    func testOnlyAPictureInsideTheProjectCanBeShown() throws {
        try make(["b.png", "a.typ", "dir/"])
        try Data("x".utf8).write(to: outside.appendingPathComponent("o.png"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("o.png"), withDestinationURL: outside.appendingPathComponent("o.png"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("gone.png"), withDestinationURL: outside.appendingPathComponent("none.png"))
        let nodes = Dictionary(uniqueKeysWithValues: TypstFileTree.children(of: "", in: root).map { ($0.name, $0) })
        XCTAssertTrue(nodes["b.png"]!.isViewableImage)
        XCTAssertFalse(nodes["a.typ"]!.isViewableImage)
        XCTAssertFalse(nodes["dir"]!.isViewableImage)
        XCTAssertFalse(nodes["o.png"]!.isViewableImage, "a link out of the project")
        XCTAssertFalse(nodes["gone.png"]!.isViewableImage, "a link to nothing")
    }

    func testLinkOutOfTheProjectIsMarkedAndCannotBeOpened() throws {
        try Data("x".utf8).write(to: outside.appendingPathComponent("o.typ"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("o.typ"), withDestinationURL: outside.appendingPathComponent("o.typ"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("dir"), withDestinationURL: outside)
        let nodes = Dictionary(uniqueKeysWithValues: TypstFileTree.children(of: "", in: root).map { ($0.name, $0) })
        XCTAssertEqual(nodes["o.typ"]?.link, .outside)
        XCTAssertFalse(nodes["o.typ"]!.isEditable)
        XCTAssertEqual(nodes["dir"]?.link, .outside)
        XCTAssertFalse(nodes["dir"]!.isExpandable)
        XCTAssertEqual(names("dir"), [])
    }

    func testLinkToAFileInsideCanBeOpened() throws {
        try make(["real.typ"])
        try fm.createSymbolicLink(at: root.appendingPathComponent("copy.typ"), withDestinationURL: root.appendingPathComponent("real.typ"))
        let copy = try XCTUnwrap(TypstFileTree.children(of: "", in: root).first { $0.name == "copy.typ" })
        XCTAssertEqual(copy.link, .inside)
        XCTAssertTrue(copy.isEditable)
    }

    func testBrokenLink() throws {
        try fm.createSymbolicLink(at: root.appendingPathComponent("gone.typ"), withDestinationURL: root.appendingPathComponent("nothing.typ"))
        let gone = try XCTUnwrap(TypstFileTree.children(of: "", in: root).first)
        XCTAssertEqual(gone.link, .broken)
        XCTAssertEqual(gone.kind, .other)
        XCTAssertFalse(gone.isEditable)
    }

    func testPathsThatLeaveTheProjectGiveNothing() throws {
        try Data("x".utf8).write(to: outside.appendingPathComponent("o.typ"))
        try make(["main.typ", "sub/"])
        XCTAssertEqual(names(".."), [])
        XCTAssertEqual(names("../outside"), [])
        XCTAssertEqual(names("a/../.."), [])
        XCTAssertEqual(names("."), [])
    }

    func testHiddenFolderPathGivesNothing() throws {
        try make([".git/config"])
        XCTAssertEqual(names(".git"), [])
    }

    func testUnreadableOrMissingFolderGivesNothing() {
        XCTAssertEqual(names("nope"), [])
    }

    func testFileInPlaceOfFolderGivesNothing() throws {
        try make(["a.typ"])
        XCTAssertEqual(names("a.typ"), [])
    }

    func testEmptyFolder() throws {
        try make(["empty/"])
        XCTAssertEqual(names("empty"), [])
    }

    func testBadgesAddUpInFolders() {
        let files = ["chapters/a.typ": TypstFileTree.Badge(errors: 1, warnings: 0),
                     "chapters/deep/b.typ": TypstFileTree.Badge(errors: 0, warnings: 2),
                     "main.typ": TypstFileTree.Badge(errors: 0, warnings: 1)]
        let all = TypstFileTree.badges(files: files)
        XCTAssertEqual(all["chapters"], TypstFileTree.Badge(errors: 1, warnings: 2))
        XCTAssertEqual(all["chapters/deep"], TypstFileTree.Badge(errors: 0, warnings: 2))
        XCTAssertEqual(all["main.typ"], TypstFileTree.Badge(errors: 0, warnings: 1))
        XCTAssertNil(all[""])
    }

    func testBadgesWithoutProblemsAddNothing() {
        let all = TypstFileTree.badges(files: ["a/b.typ": TypstFileTree.Badge()])
        XCTAssertNil(all["a"])
    }
}
