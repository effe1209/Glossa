import XCTest
@testable import DocumentKind

final class DocumentKindTests: XCTestCase {
    private func kind(_ path: String) -> DocumentKind? { DocumentKind(url: URL(fileURLWithPath: path)) }

    func testPDFExtensionsAreCaseInsensitive() {
        for name in ["a.pdf", "a.PDF", "a.Pdf", "/tmp/dir.with.dots/report.pdf"] {
            XCTAssertEqual(kind(name), .pdf, name)
        }
    }

    func testMarkdownExtensions() {
        for name in ["a.md", "a.MD", "a.markdown", "a.Markdown"] {
            XCTAssertEqual(kind(name), .markdown, name)
        }
    }

    func testEPUBExtensions() {
        for name in ["a.epub", "a.EPUB"] {
            XCTAssertEqual(kind(name), .epub, name)
        }
    }

    func testAnUnknownExtensionIsNeverAPDF() {
        for name in ["a.typ", "a.txt", "a.docx", "a.pdf.txt", "a.md.bak", "a.epub.zip", "a.pdfx", "a.typst"] {
            XCTAssertNil(kind(name), name)
        }
    }

    func testNoExtensionIsNotAPDF() {
        for name in ["/tmp/report", "/tmp/folder/", "/tmp/.pdf", "/tmp/.md", "/tmp/archive."] {
            XCTAssertNil(kind(name), name)
        }
    }

    func testTheLastExtensionDecides() {
        XCTAssertEqual(kind("a.md.pdf"), .pdf)
        XCTAssertEqual(kind("a.pdf.md"), .markdown)
        XCTAssertEqual(kind("a.pdf.epub"), .epub)
    }

    func testRemoteURLsAreClassifiedByTheirPathExtension() {
        XCTAssertEqual(DocumentKind(url: URL(string: "https://example.com/files/a.pdf")!), .pdf)
        XCTAssertNil(DocumentKind(url: URL(string: "https://example.com/files/a.typ")!))
    }

    /// The open gate and the classifier must never drift: a URL is openable exactly
    /// when it has a kind.
    func testClassificationAgreesWithTheOpenGate() {
        let extensions = ["pdf", "PDF", "md", "markdown", "MD", "epub", "EPUB", "typ", "txt", "", "png", "html", "mdx"]
        for ext in extensions {
            let url = URL(fileURLWithPath: ext.isEmpty ? "/tmp/file" : "/tmp/file.\(ext)")
            XCTAssertEqual(DocumentKind(url: url) != nil, url.glossaIsOpenableDocument, ".\(ext)")
        }
    }
}
