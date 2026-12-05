import Foundation
import XCTest
@testable import TypstWorkspace

/// The paths a file writes to reach other files, found and brought up to date after a rename or a move.
final class TypstReferenceRewriterTests: XCTestCase {
    private typealias R = TypstReferenceRewriter

    private func texts(_ source: String) -> [String] { R.references(in: source).map(\.text) }

    // MARK: Finding

    func testFindsThePathsOfTheFunctionsAndKeywordsThatReadFiles() {
        let source = """
        #include "chapters/a.typ"
        #import "lib.typ": helper
        #image("img/x.png", width: 50%)
        #figure(image("/figs/y.svg"), caption: [c])
        #let d = csv("data/t.csv")
        #bibliography("refs.bib")
        #read ( "notes.txt" )
        #pdf.embed("a.pdf")
        """
        XCTAssertEqual(texts(source), ["chapters/a.typ", "lib.typ", "img/x.png", "/figs/y.svg", "data/t.csv", "refs.bib", "notes.txt", "a.pdf"])
    }

    func testIgnoresCommentsRawTextAndOtherStrings() {
        let source = """
        // #image("in-line-comment.png")
        /* #image("in-block.png") /* nested #image("deep.png") */ #image("still-comment.png") */
        `#image("raw.png")` and ```
        #image("raw-block.png")
        ```
        #text("hello") #let s = "image(\"fake.png\")"
        #x.image("method.png")
        And markup with "quotes" and "more quotes".
        #image("real.png")
        """
        XCTAssertEqual(texts(source), ["real.png"])
    }

    func testEscapesDoNotOpenSomethingNew() {
        // `\"` and `\/` in markup are escapes; the comment-like text after `\/` is not a comment.
        let source = "A \\\" quote and \\// not a comment #image(\"ok.png\")\n"
        XCTAssertEqual(texts(source), ["ok.png"])
    }

    func testReportsTheLineAndTheRangeOfTheText() {
        let source = "a\n\n#image(\"x/y.png\")\n"
        let ref = R.references(in: source)
        XCTAssertEqual(ref.count, 1)
        XCTAssertEqual(ref[0].line, 2)
        XCTAssertEqual((source as NSString).substring(with: ref[0].range), "x/y.png")
    }

    func testLinesCountThroughCommentsAndRawBlocks() {
        let source = "/* one\ntwo */\n```\nraw\n```\n#image(\"a.png\")"
        XCTAssertEqual(R.references(in: source).first?.line, 5)
    }

    func testAnUnclosedStringEndsTheSearchWithoutCrashing() {
        XCTAssertEqual(texts("#image(\"a.png\") #image(\"never closed"), ["a.png"])
        XCTAssertEqual(texts("/* never closed #image(\"x.png\")"), [])
    }

    // MARK: Paths

    func testResolveReadsAPathFromTheFolderOfTheFileOrFromTheRoot() {
        XCTAssertEqual(R.resolve("img/x.png", from: "chapters/a.typ"), "chapters/img/x.png")
        XCTAssertEqual(R.resolve("../img/x.png", from: "chapters/a.typ"), "img/x.png")
        XCTAssertEqual(R.resolve("/img/x.png", from: "chapters/a.typ"), "img/x.png")
        XCTAssertEqual(R.resolve("./b.typ", from: "main.typ"), "b.typ")
        XCTAssertEqual(R.resolve("a/../b.typ", from: "main.typ"), "b.typ")
    }

    func testResolveLeavesAloneWhatIsNotAProjectFile() {
        XCTAssertNil(R.resolve("@preview/cetz:0.2.0", from: "main.typ"))
        XCTAssertNil(R.resolve("https://example.com/x.png", from: "main.typ"))
        XCTAssertNil(R.resolve("../../outside.png", from: "chapters/a.typ"), "climbs out of the project")
        XCTAssertNil(R.resolve("", from: "main.typ"))
        XCTAssertNil(R.resolve("a\\b.png", from: "main.typ"))
    }

    func testRelativePathToATargetFromAFile() {
        XCTAssertEqual(R.relativePath(to: "img/x.png", from: "main.typ"), "img/x.png")
        XCTAssertEqual(R.relativePath(to: "img/x.png", from: "chapters/a.typ"), "../img/x.png")
        XCTAssertEqual(R.relativePath(to: "chapters/b.typ", from: "chapters/a.typ"), "b.typ")
        XCTAssertEqual(R.relativePath(to: "chapters/sub/b.typ", from: "chapters/a.typ"), "sub/b.typ")
        XCTAssertEqual(R.relativePath(to: "a/b/c.typ", from: "a/d/e/f.typ"), "../../b/c.typ")
        XCTAssertEqual(R.relativePath(to: "main.typ", from: "a/b/c.typ"), "../../main.typ")
        XCTAssertEqual(R.relativePath(to: "a", from: "a/x.typ"), "../a", "a file named like the folder it is written from")
    }

    // MARK: Rewriting

    private func rewrite(_ source: String, at path: String, to newPath: String? = nil, moved: [String: String] = [:],
                         existing: Set<String>) -> R.Outcome {
        R.rewrite(source, at: path, movedTo: newPath ?? path, mapping: { moved[$0] }, exists: { existing.contains($0) })
    }

    func testAFileThatMovedIsReachedByItsNewPathInEveryStyle() {
        let source = "#include \"chapters/a.typ\"\n#include \"/chapters/a.typ\"\n#include \"./chapters/a.typ\"\n"
        let out = rewrite(source, at: "main.typ", moved: ["chapters/a.typ": "part/one.typ"], existing: ["chapters/a.typ"])
        XCTAssertEqual(out.text, "#include \"part/one.typ\"\n#include \"/part/one.typ\"\n#include \"part/one.typ\"\n")
        XCTAssertEqual(out.changes.map(\.line), [0, 1, 2])
        XCTAssertEqual(out.changes.first?.old, "chapters/a.typ")
        XCTAssertEqual(out.changes.first?.new, "part/one.typ")
    }

    func testRelativePathsFromASubfolderClimbToTheNewPlace() {
        let source = "#image(\"../img/x.png\")"
        let out = rewrite(source, at: "chapters/a.typ", moved: ["img/x.png": "media/img/x.png"], existing: ["img/x.png"])
        XCTAssertEqual(out.text, "#image(\"../media/img/x.png\")")
    }

    func testTheFileThatMovedKeepsReachingWhatDidNot() {
        // chapters/a.typ moves to a.typ: its relative paths are written again from the new folder.
        let source = "#image(\"../img/x.png\")\n#image(\"/img/y.png\")\n#include \"b.typ\""
        let out = rewrite(source, at: "chapters/a.typ", to: "a.typ",
                          existing: ["img/x.png", "img/y.png", "chapters/b.typ"])
        XCTAssertEqual(out.text, "#image(\"img/x.png\")\n#image(\"/img/y.png\")\n#include \"chapters/b.typ\"")
        XCTAssertEqual(out.changes.count, 2, "the root-relative path was right and is left alone")
    }

    func testAFolderThatMovedCarriesItsFilesAndTheirPathsToEachOther() {
        // chapters/ becomes book/chapters/; a.typ includes its neighbour and the root's lib.
        let source = "#include \"b.typ\"\n#import \"../lib.typ\": f"
        let out = rewrite(source, at: "chapters/a.typ", to: "book/chapters/a.typ",
                          moved: ["chapters/a.typ": "book/chapters/a.typ", "chapters/b.typ": "book/chapters/b.typ"],
                          existing: ["chapters/b.typ", "lib.typ"])
        XCTAssertEqual(out.text, "#include \"b.typ\"\n#import \"../../lib.typ\": f", "the neighbour moved with it, the lib did not")
        XCTAssertEqual(out.changes.count, 1)
    }

    func testPathsThatLeadNowhereOrOutsideAreLeftAlone() {
        let source = "#image(\"missing.png\")\n#include \"@preview/x:1.0.0\"\n#image(\"../../out.png\")\n#image(\"https://a.b/c.png\")"
        let out = rewrite(source, at: "chapters/a.typ", to: "a.typ", existing: [])
        XCTAssertEqual(out.text, source)
        XCTAssertTrue(out.changes.isEmpty)
    }

    func testAPathThatDoesNotMoveKeepsItsOwnWriting() {
        // Another file moves; this one's paths, however they are spelled, are not touched.
        let source = "#image(\"./img/x.png\")\n#image(\"img/../img/x.png\")"
        let out = rewrite(source, at: "main.typ", moved: ["other.typ": "new.typ"], existing: ["img/x.png", "other.typ"])
        XCTAssertEqual(out.text, source)
        XCTAssertTrue(out.changes.isEmpty)
    }

    func testNothingMovedNothingChanges() {
        let source = "#image(\"img/x.png\")"
        let out = rewrite(source, at: "main.typ", existing: ["img/x.png"])
        XCTAssertEqual(out.text, source)
        XCTAssertTrue(out.changes.isEmpty)
    }

    func testRenamingOnlyTheNameKeepsTheFolderAndTheStyle() {
        let source = "#image(\"img/x.png\")\n#image(\"/img/x.png\")"
        let out = rewrite(source, at: "main.typ", moved: ["img/x.png": "img/photo.png"], existing: ["img/x.png"])
        XCTAssertEqual(out.text, "#image(\"img/photo.png\")\n#image(\"/img/photo.png\")")
    }

    func testANewPathWithAQuoteOrBackslashIsEscaped() {
        let out = rewrite("#image(\"a.png\")", at: "main.typ", moved: ["a.png": "we\"ird.png"], existing: ["a.png"])
        XCTAssertEqual(out.text, "#image(\"we\\\"ird.png\")")
    }

    func testSeveralChangesInOneLineKeepTheirPlace() {
        let source = "#grid(image(\"a.png\"), image(\"b.png\"), image(\"a.png\"))"
        let out = rewrite(source, at: "main.typ", moved: ["a.png": "long/folder/a.png"], existing: ["a.png", "b.png"])
        XCTAssertEqual(out.text, "#grid(image(\"long/folder/a.png\"), image(\"b.png\"), image(\"long/folder/a.png\"))")
        XCTAssertEqual(out.changes.count, 2)
    }

    func testUnicodeBeforeAPathDoesNotShiftTheRanges() {
        let source = "È già così 😀 #image(\"a.png\")"
        let out = rewrite(source, at: "main.typ", moved: ["a.png": "b/a.png"], existing: ["a.png"])
        XCTAssertEqual(out.text, "È già così 😀 #image(\"b/a.png\")")
    }
}
