import XCTest
import UniformTypeIdentifiers
@testable import MarkdownSavePanel

@MainActor
final class MarkdownSavePanelTests: XCTestCase {
    // MARK: The Markdown default, which must not change

    func testMarkdownNamesKeepTheirRule() {
        XCTAssertEqual(MarkdownSavePanel.markdownFileName(for: "Untitled"), "Untitled.md")
        XCTAssertEqual(MarkdownSavePanel.markdownFileName(for: "notes.markdown"), "notes.markdown")
        XCTAssertEqual(MarkdownSavePanel.markdownFileName(for: "Notes.MD"), "Notes.MD")
        XCTAssertEqual(MarkdownSavePanel.markdownFileName(for: "a.txt"), "a.txt.md")
    }

    func testTheMarkdownTypesStillComeFromTheOpenGateExtensions() {
        let extensions = MarkdownSavePanel.allowedContentTypes.flatMap { $0.tags[.filenameExtension] ?? [] }
        XCTAssertEqual(Set(extensions), Set(URL.glossaMarkdownExtensions))
    }

    // MARK: Other types through the same panel

    func testANameGetsTheFirstExtensionOfTheTypes() {
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "Report", allowedTypes: [.pdf]), "Report.pdf")
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "Draft", allowedTypes: [.plainText]), "Draft.txt")
    }

    func testANameAlreadyEndingInAnAllowedExtensionIsKept() {
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "Report.pdf", allowedTypes: [.pdf]), "Report.pdf")
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "Report.PDF", allowedTypes: [.pdf]), "Report.PDF")
    }

    func testAnyOfSeveralTypesCounts() {
        let types: [UTType] = [.pdf, .plainText]
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "a.txt", allowedTypes: types), "a.txt")
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "a", allowedTypes: types), "a.pdf")
    }

    func testAnUnknownTypeFromAnExtensionIsUsable() throws {
        let typ = try XCTUnwrap(UTType(filenameExtension: "typ"))
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "Thesis", allowedTypes: [typ]), "Thesis.typ")
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "Thesis.typ", allowedTypes: [typ]), "Thesis.typ")
    }

    func testNoTypesLeavesTheNameAsItIs() {
        XCTAssertEqual(MarkdownSavePanel.fileName(for: "Anything", allowedTypes: []), "Anything")
    }

    func testTheMarkdownTypesGiveTheMarkdownRuleExceptForTheExtensionOrder() {
        // Passing the Markdown types explicitly names a file the way the default does.
        let types = MarkdownSavePanel.allowedContentTypes
        for name in ["Untitled", "notes.markdown", "Notes.MD"] {
            XCTAssertEqual(MarkdownSavePanel.fileName(for: name, allowedTypes: types),
                           MarkdownSavePanel.markdownFileName(for: name), name)
        }
    }
}
