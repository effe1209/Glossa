import Foundation
import XCTest
@testable import TypstWorkspace

/// "Locate…": which path a missing-file problem is about, and the path that reaches the file the reader picks.
final class TypstResourceLocatorTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var outside: URL!

    override func setUpWithError() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("glossa-loc-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("project", isDirectory: true)
        outside = base.appendingPathComponent("elsewhere", isDirectory: true)
        for folder in [root.appendingPathComponent("chapters"), root.appendingPathComponent("img"), outside!] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("png".utf8).write(to: root.appendingPathComponent("img/found.png"))
        try Data("outside".utf8).write(to: outside.appendingPathComponent("pic.png"))
        try Data("a,b".utf8).write(to: outside.appendingPathComponent("data.csv"))
    }

    override func tearDown() { try? fm.removeItem(at: root.deletingLastPathComponent()) }

    // MARK: Which path

    func testTheDiagnosticOverTheStringPicksThatPath() {
        let source = "#image(\"a.png\")\n#image(\"b.png\")\n"
        let second = (source as NSString).range(of: "\"b.png\"")
        let found = TypstResourceLocator.reference(over: second.location..<(second.location + second.length), in: source, file: "main.typ",
                                                   searchedAt: root.appendingPathComponent("b.png").path, root: root)
        XCTAssertEqual(found?.text, "b.png")
    }

    func testTheDiagnosticOverTheWholeCallPicksThePathInIt() {
        let source = "x\n#csv(\"d.csv\")\n"
        let call = (source as NSString).range(of: "csv(\"d.csv\")")
        let found = TypstResourceLocator.reference(over: call.location..<(call.location + call.length), in: source, file: "main.typ", searchedAt: nil, root: root)
        XCTAssertEqual(found?.text, "d.csv")
    }

    func testADiagnosticOverJustPartOfThePathStillPicksIt() {
        let source = "#image(\"abcdef.png\")\n"
        let inner = (source as NSString).range(of: "cd")
        let found = TypstResourceLocator.reference(over: inner.location..<(inner.location + inner.length), in: source, file: "main.typ",
                                                   searchedAt: nil, root: root)
        XCTAssertEqual(found?.text, "abcdef.png")
    }

    func testAPackagePathIsNeverTheOneALocalFileIsMissingFrom() {
        let source = "#image(\"@preview/x:1/a.png\")\n"
        let range = (source as NSString).range(of: "\"@preview/x:1/a.png\"")
        XCTAssertNil(TypstResourceLocator.reference(over: range.location..<(range.location + range.length), in: source, file: "main.typ",
                                                    searchedAt: root.appendingPathComponent("a.png").path, root: root))
    }

    func testAPathInACommentOrElsewhereIsNotTheOne() {
        let source = "// image(\"a.png\")\ntext\n#image(\"b.png\")\n"
        let first = (source as NSString).range(of: "text")
        XCTAssertNil(TypstResourceLocator.reference(over: first.location..<(first.location + 1), in: source, file: "main.typ", searchedAt: nil, root: root))
    }

    func testATextThatChangedSinceTheCompilationIsNotGuessedAt() {
        // The problem was about "a.png"; the text there now says something else.
        let source = "#image(\"other.png\")\n"
        let range = (source as NSString).range(of: "\"other.png\"")
        XCTAssertNil(TypstResourceLocator.reference(over: range.location..<(range.location + range.length), in: source, file: "main.typ",
                                                    searchedAt: root.appendingPathComponent("a.png").path, root: root))
    }

    func testThePathIsResolvedFromTheFileThatWritesItWhenCheckingWhereTypstLooked() {
        let source = "#image(\"../img/a.png\")\n"
        let range = (source as NSString).range(of: "\"../img/a.png\"")
        let span = range.location..<(range.location + range.length)
        XCTAssertNotNil(TypstResourceLocator.reference(over: span, in: source, file: "chapters/one.typ", searchedAt: root.appendingPathComponent("img/a.png").path, root: root))
        XCTAssertNil(TypstResourceLocator.reference(over: span, in: source, file: "chapters/one.typ", searchedAt: root.appendingPathComponent("chapters/img/a.png").path, root: root))
    }

    // MARK: The path to write

    func testAFileInsideTheProjectIsReachedWithoutCopying() throws {
        let fix = try TypstResourceLocator.fix(picked: root.appendingPathComponent("img/found.png"), root: root, file: "chapters/one.typ", original: "gone.png")
        XCTAssertEqual(fix, TypstResourceLocator.Fix(text: "../img/found.png", copied: false, projectPath: "img/found.png"))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("assets").path), "nothing was copied")
    }

    func testARootRelativePathStaysFromTheRoot() throws {
        let fix = try TypstResourceLocator.fix(picked: root.appendingPathComponent("img/found.png"), root: root, file: "chapters/one.typ", original: "/gone.png")
        XCTAssertEqual(fix.text, "/img/found.png")
    }

    func testAFileFromOutsideIsCopiedIntoAssetsAndTheCopyIsReached() throws {
        let fix = try TypstResourceLocator.fix(picked: outside.appendingPathComponent("pic.png"), root: root, file: "main.typ", original: "pic.png")
        XCTAssertEqual(fix, TypstResourceLocator.Fix(text: "assets/pic.png", copied: true, projectPath: "assets/pic.png"))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("assets/pic.png")), Data("outside".utf8))
        // From a subfolder, the copy is reached by going up.
        let fromChapter = try TypstResourceLocator.fix(picked: outside.appendingPathComponent("pic.png"), root: root, file: "chapters/one.typ", original: "pic.png")
        XCTAssertEqual(fromChapter.text, "../assets/pic.png")
        XCTAssertFalse(fromChapter.copied, "the same picture is the copy already there")
    }

    func testAFileThatIsNotAPictureIsCopiedToo() throws {
        let fix = try TypstResourceLocator.fix(picked: outside.appendingPathComponent("data.csv"), root: root, file: "main.typ", original: "data.csv")
        XCTAssertEqual(fix.text, "assets/data.csv")
        XCTAssertTrue(fix.copied)
    }

    func testADifferentFileWithTheSameNameGetsAFreeName() throws {
        try fm.createDirectory(at: root.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("different".utf8).write(to: root.appendingPathComponent("assets/pic.png"))
        let fix = try TypstResourceLocator.fix(picked: outside.appendingPathComponent("pic.png"), root: root, file: "main.typ", original: "pic.png")
        XCTAssertEqual(fix.text, "assets/pic 2.png")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("assets/pic.png")), Data("different".utf8), "the other file was not touched")
    }

    func testACopyThatCannotBeMadeIsAnError() throws {
        try Data("file".utf8).write(to: root.appendingPathComponent("assets"))
        XCTAssertThrowsError(try TypstResourceLocator.fix(picked: outside.appendingPathComponent("pic.png"), root: root, file: "main.typ", original: "pic.png"))
    }

    func testEscapingForAStringLiteral() {
        XCTAssertEqual(TypstResourceLocator.escaped("a \"b\" \\c.png"), "a \\\"b\\\" \\\\c.png")
        XCTAssertEqual(TypstResourceLocator.escaped("plain.png"), "plain.png")
    }

    func testOnlyPictureFilesAreTakenFromADrop() {
        let urls = [URL(fileURLWithPath: "/a/x.PNG"), URL(fileURLWithPath: "/a/doc.pdf"), URL(fileURLWithPath: "/a/notes.txt"),
                    URL(string: "https://example.com/y.png")!]
        XCTAssertEqual(TypstAssetImporter.pictures(in: urls).map(\.lastPathComponent), ["x.PNG", "doc.pdf"])
    }
}
