import XCTest
@testable import DocumentKind

/// The extension gate in `URL+PageFlowDocumentIdentity.swift`: which files Glossa lets into its open
/// paths (Open With, drag and drop, Recent Files, local links).
final class DocumentGateTests: XCTestCase {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    func testTheTypstExtensionsAreExactlyTyp() {
        XCTAssertEqual(URL.glossaTypstExtensions, ["typ"])
    }

    func testTypstExtensionsAreCaseInsensitive() {
        for name in ["a.typ", "a.TYP", "a.Typ", "/tmp/dir.with.dots/paper.typ", "/tmp/my paper (draft).typ", "/tmp/日本語.typ"] {
            XCTAssertTrue(url(name).glossaIsTypst, name)
        }
    }

    func testOnlyTheLastExtensionMakesATypstSource() {
        for name in ["a.typ.txt", "a.typ.bak", "a.typst", "a.ty", "a.typp", "a.pdf", "a.md", "a.tex", "a.txt"] {
            XCTAssertFalse(url(name).glossaIsTypst, name)
        }
        XCTAssertTrue(url("a.txt.typ").glossaIsTypst)
    }

    func testNoExtensionIsNotTypst() {
        // A name that is only ".typ" is a hidden file called "typ", not a Typst source.
        for name in ["/tmp/paper", "/tmp/folder/", "/tmp/.typ", "/tmp/archive."] {
            XCTAssertFalse(url(name).glossaIsTypst, name)
        }
    }

    func testRemoteURLsAreJudgedByTheirPathExtension() {
        XCTAssertTrue(URL(string: "https://example.com/files/a.typ")!.glossaIsTypst)
        // The query string is not part of the path, so it cannot change the answer.
        XCTAssertTrue(URL(string: "https://example.com/files/a.typ?download=1.pdf")!.glossaIsTypst)
        XCTAssertFalse(URL(string: "https://example.com/files/a.pdf?name=a.typ")!.glossaIsTypst)
        XCTAssertFalse(URL(string: "https://example.com/files/a.html")!.glossaIsTypst)
    }

    func testTheOpenGateAcceptsTypstAndKeepsEverythingItAcceptedBefore() {
        for name in ["a.pdf", "a.PDF", "a.md", "a.markdown", "a.MD", "a.epub", "a.EPUB", "a.typ", "a.TYP"] {
            XCTAssertTrue(url(name).glossaIsOpenableDocument, name)
        }
    }

    func testTheOpenGateStillRefusesWhatItRefusedBefore() {
        for name in ["a.txt", "a.docx", "a.png", "a.html", "a.mdx", "a.tex", "a.typst", "a.typ.bak", "a.pdf.txt",
                     "/tmp/file", "/tmp/.typ", "/tmp/.pdf", "/tmp/folder/"] {
            XCTAssertFalse(url(name).glossaIsOpenableDocument, name)
        }
    }

    /// Each openable extension belongs to exactly one family, so a file is never routed two ways.
    func testTheFamiliesDoNotOverlap() {
        for ext in ["pdf", "md", "markdown", "epub", "typ", "TYP", "Md", "txt"] {
            let u = url("/tmp/file.\(ext)")
            let families = [u.pathExtension.lowercased() == "pdf", u.glossaIsMarkdown, u.glossaIsEPUB, u.glossaIsTypst]
            XCTAssertLessThanOrEqual(families.filter { $0 }.count, 1, ext)
            XCTAssertEqual(families.contains(true), u.glossaIsOpenableDocument, ext)
        }
    }
}
