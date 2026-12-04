import Foundation
import XCTest
@testable import TypstWorkspace

/// T6.2: which file of a project folder is compiled, on real folders.
final class TypstMainFileResolverTests: XCTestCase {
    private var base: URL!
    private var root: URL { base.appendingPathComponent("project", isDirectory: true) }
    private let fm = FileManager.default
    typealias Reason = TypstMainFileResolver.Reason

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-main-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    /// Makes the files (a name ending in `/` is an empty folder).
    private func make(_ files: [String]) throws {
        for path in files {
            let url = root.appendingPathComponent(path)
            if path.hasSuffix("/") {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("// \(path)\n".utf8).write(to: url)
            }
        }
    }

    private func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func resolve(chosen: String? = nil) -> TypstMainFileResolver.Resolution {
        TypstMainFileResolver.resolve(root: root, chosen: chosen)
    }

    // MARK: The eight shapes

    func test1_MainTypAtTheRootWithChaptersAndPictures() throws {
        try make(["main.typ", "chapters/a.typ", "chapters/b.typ", "assets/cat.png", "refs.bib"])
        XCTAssertEqual(resolve().outcome, .resolved("main.typ", .mainTyp))
    }

    func test2_TheOnlyTypstFileAtTheRootEvenWithOthersInSubfolders() throws {
        try make(["thesis.typ", "chapters/a.typ", "notes.txt"])
        XCTAssertEqual(resolve().outcome, .resolved("thesis.typ", .onlyDocument))
    }

    func test3_SeveralAtTheRootAndNoMainAsksWhichInOrder() throws {
        try make(["paper.typ", "slides.typ", "Notes.typ"])
        XCTAssertEqual(resolve().outcome, .choose(["Notes.typ", "paper.typ", "slides.typ"]))
    }

    func test4_APackageNamesItsEntrypoint() throws {
        try make(["src/lib.typ", "other.typ", "example.typ"])
        try write("typst.toml", """
        [package]
        name = "demo"
        version = "0.1.0"
        entrypoint = "src/lib.typ"
        """)
        XCTAssertEqual(resolve().outcome, .resolved("src/lib.typ", .manifest))
    }

    func test5_ATemplateNamesItsEntrypoint() throws {
        try make(["template/main.typ", "a.typ", "b.typ"])
        try write("typst.toml", """
        [package]
        name = "tpl"
        [template]
        path = "template"
        entrypoint = "template/main.typ"
        """)
        XCTAssertEqual(resolve().outcome, .resolved("template/main.typ", .manifest), "no entrypoint in [package]: the template's")
    }

    func test6_NoTypstFileAtTheRootOffersTheOnesBelow() throws {
        try make(["src/one.typ", "src/deep/two.typ", ".hidden/secret.typ", "readme.md"])
        XCTAssertEqual(resolve().outcome, .choose(["src/one.typ", "src/deep/two.typ"]), "hidden folders are not searched")
    }

    func test7_AFolderWithNoTypstFileIsNone() throws {
        try make(["readme.md", "assets/", "data.csv"])
        XCTAssertEqual(resolve().outcome, .none)
        XCTAssertEqual(resolve().discardedChoice, nil)
    }

    func test8_TheReadersChoiceWinsOverMainTyp() throws {
        try make(["main.typ", "slides.typ", "paper.typ"])
        XCTAssertEqual(resolve(chosen: "slides.typ").outcome, .resolved("slides.typ", .chosen))
        XCTAssertNil(resolve(chosen: "slides.typ").discardedChoice)
    }

    func testSeveralAtTheRootAreOfferedWithoutTheOnesBelow() throws {
        try make(["a.typ", "b.typ", "chapters/c.typ"])
        XCTAssertEqual(resolve().outcome, .choose(["a.typ", "b.typ"]), "the ones below are offered only when the root has none")
    }

    func testAHiddenFileCannotBeChosenAsTheMain() throws {
        try make([".draft.typ", ".hidden/x.typ", "sub/.y.typ", "main.typ"])
        for hidden in [".draft.typ", ".hidden/x.typ", "sub/.y.typ"] {
            XCTAssertEqual(resolve(chosen: hidden).discardedChoice, hidden)
            XCTAssertEqual(resolve(chosen: hidden).outcome, .resolved("main.typ", .mainTyp))
        }
    }

    // MARK: The choice that is no longer good

    func testAChoiceThatWasDeletedIsDroppedAndTheRulesRunAsIfThereWasNone() throws {
        try make(["main.typ"])
        let result = resolve(chosen: "gone.typ")
        XCTAssertEqual(result.outcome, .resolved("main.typ", .mainTyp))
        XCTAssertEqual(result.discardedChoice, "gone.typ")
    }

    func testAChoiceThatIsNotATypstFileOrLeavesTheFolderIsDropped() throws {
        try make(["main.typ", "notes.txt"])
        try fm.createDirectory(at: base.appendingPathComponent("outside"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: base.appendingPathComponent("outside.typ"))
        for bad in ["notes.txt", "../outside.typ", "/etc/hosts.typ", "chapters", ""] {
            let result = resolve(chosen: bad)
            XCTAssertEqual(result.outcome, .resolved("main.typ", .mainTyp), bad)
            XCTAssertEqual(result.discardedChoice, bad, bad)
        }
    }

    func testAChoiceWrittenWithDotsIsTheSameFile() throws {
        try make(["main.typ", "chapters/a.typ"])
        XCTAssertEqual(resolve(chosen: "./chapters//a.typ").outcome, .resolved("chapters/a.typ", .chosen))
    }

    // MARK: Priorities

    func testMainTypWinsOverTheManifest() throws {
        try make(["main.typ", "lib.typ"])
        try write("typst.toml", "[package]\nentrypoint = \"lib.typ\"\n")
        XCTAssertEqual(resolve().outcome, .resolved("main.typ", .mainTyp))
    }

    func testTheManifestWinsOverTheOnlyDocument() throws {
        try make(["a.typ", "src/lib.typ"])
        try write("typst.toml", "[package]\nentrypoint = \"src/lib.typ\"\n")
        XCTAssertEqual(resolve().outcome, .resolved("src/lib.typ", .manifest))
    }

    func testAManifestEntrypointThatIsNotThereIsIgnored() throws {
        try make(["only.typ"])
        try write("typst.toml", "[package]\nentrypoint = \"missing.typ\"\n")
        XCTAssertEqual(resolve().outcome, .resolved("only.typ", .onlyDocument))
    }

    func testAManifestEntrypointOutsideTheFolderIsIgnored() throws {
        try make(["only.typ"])
        try Data("x".utf8).write(to: base.appendingPathComponent("evil.typ"))
        try write("typst.toml", "[package]\nentrypoint = \"../evil.typ\"\n")
        XCTAssertEqual(resolve().outcome, .resolved("only.typ", .onlyDocument))
    }

    func testAManifestEntrypointWithADotSlashIsUnderstood() throws {
        try make(["a.typ", "b.typ", "lib.typ"])
        try write("typst.toml", "[package]\nentrypoint = \"./lib.typ\"\n")
        XCTAssertEqual(resolve().outcome, .resolved("lib.typ", .manifest))
    }

    // MARK: What counts as a Typst file at the root

    func testHiddenFilesAreNotCandidates() throws {
        try make([".draft.typ", "real.typ"])
        XCTAssertEqual(resolve().outcome, .resolved("real.typ", .onlyDocument))
    }

    func testAFolderNamedLikeTheMainFileIsNotIt() throws {
        try make(["main.typ/inner.txt", "doc.typ"])
        XCTAssertEqual(resolve().outcome, .resolved("doc.typ", .onlyDocument))
    }

    func testTheExtensionIsReadInAnyCase() throws {
        try make(["Report.TYP"])
        XCTAssertEqual(resolve().outcome, .resolved("Report.TYP", .onlyDocument))
    }

    func testMainTypIsNotMistakenForADifferentCaseName() throws {
        try make(["Main.typ", "other.typ"])
        XCTAssertEqual(resolve().outcome, .choose(["Main.typ", "other.typ"]), "only the exact name is the main file")
    }

    func testNamesAreInNaturalOrder() throws {
        try make(["ch10.typ", "ch2.typ", "ch1.typ"])
        XCTAssertEqual(resolve().outcome, .choose(["ch1.typ", "ch2.typ", "ch10.typ"]))
    }

    // MARK: Links

    func testALinkToAFileInsideTheFolderCounts() throws {
        try make(["real/doc.typ"])
        try fm.createSymbolicLink(at: root.appendingPathComponent("main.typ"), withDestinationURL: root.appendingPathComponent("real/doc.typ"))
        XCTAssertEqual(resolve().outcome, .resolved("main.typ", .mainTyp))
    }

    func testALinkToAFileOutsideTheFolderDoesNot() throws {
        try make(["other.typ"])
        try Data("x".utf8).write(to: base.appendingPathComponent("outside.typ"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("main.typ"), withDestinationURL: base.appendingPathComponent("outside.typ"))
        XCTAssertEqual(resolve().outcome, .resolved("other.typ", .onlyDocument), "the link out is not the main file nor a candidate")
    }

    func testABrokenLinkIsNotAFile() throws {
        try make(["other.typ"])
        try fm.createSymbolicLink(at: root.appendingPathComponent("main.typ"), withDestinationURL: root.appendingPathComponent("nowhere.typ"))
        XCTAssertEqual(resolve().outcome, .resolved("other.typ", .onlyDocument))
    }

    func testAProjectReachedThroughALinkedFolderResolves() throws {
        try make(["main.typ"])
        let link = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        XCTAssertEqual(TypstMainFileResolver.resolve(root: link).outcome, .resolved("main.typ", .mainTyp))
    }

    func testALinkToAFolderIsNotEnteredWhenSearchingBelow() throws {
        try make(["real/x.typ"])
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: root.appendingPathComponent("real"))
        XCTAssertEqual(resolve().outcome, .choose(["real/x.typ"]), "not also as alias/x.typ")
    }

    func testTheSearchBelowIsBoundedInDepthAndCount() throws {
        try make(["a/b/c/d/too-deep.typ", "a/b/c/ok.typ"])
        XCTAssertEqual(resolve().outcome, .choose(["a/b/c/ok.typ"]), "four folders down is beyond the search")
        for index in 0..<(TypstMainFileResolver.candidateLimit + 20) { try make(["many/f\(index).typ"]) }
        guard case .choose(let list) = resolve().outcome else { return XCTFail() }
        XCTAssertLessThanOrEqual(list.count, TypstMainFileResolver.candidateLimit)
    }

    // MARK: Reading typst.toml

    func testTheManifestParser() {
        let e = TypstMainFileResolver.entrypoint(inManifest:)
        XCTAssertEqual(e("[package]\nentrypoint = \"lib.typ\""), "lib.typ")
        XCTAssertEqual(e("[package]\nentrypoint='lib.typ' # the entry"), "lib.typ", "literal string, comment after")
        XCTAssertEqual(e("[package] # header comment\nentrypoint = \"lib.typ\""), "lib.typ")
        XCTAssertEqual(e("[ package ]\n  entrypoint   =   \"lib.typ\"  "), "lib.typ")
        XCTAssertEqual(e("[template]\nentrypoint = \"t/main.typ\"\n[package]\nentrypoint = \"lib.typ\""), "lib.typ", "package first")
        XCTAssertEqual(e("[tool.other]\nentrypoint = \"nope.typ\""), nil, "another table")
        XCTAssertEqual(e("[package]\nname = \"x\""), nil)
        XCTAssertEqual(e("[package]\nentrypoint_alt = \"x.typ\"\nentrypoint = \"y.typ\""), "y.typ", "a longer key is another key")
        XCTAssertEqual(e("[package]\nentrypoint = \"\""), nil, "empty")
        XCTAssertEqual(e("[package]\nentrypoint = lib.typ"), nil, "not a string")
        XCTAssertEqual(e("[package]\nentrypoint = \"unterminated"), nil)
        XCTAssertEqual(e("[package]\nentrypoint = \"a\\\\b.typ\""), "a\\b.typ", "escaped backslash")
        XCTAssertEqual(e("entrypoint = \"top.typ\""), nil, "before any table")
        XCTAssertEqual(e("[package]\nentrypoint = \"first.typ\"\nentrypoint = \"second.typ\""), "first.typ")
        XCTAssertEqual(e("[package]\r\nentrypoint = \"crlf.typ\"\r\n"), "crlf.typ")
    }

    func testAManifestThatIsNotTextIsIgnored() throws {
        try make(["a.typ"])
        try Data([0xFF, 0xFE, 0x00, 0x81]).write(to: root.appendingPathComponent("typst.toml"))
        XCTAssertEqual(resolve().outcome, .resolved("a.typ", .onlyDocument))
    }
}
