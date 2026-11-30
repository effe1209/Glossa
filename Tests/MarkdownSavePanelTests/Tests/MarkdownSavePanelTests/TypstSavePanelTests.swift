import XCTest
@testable import MarkdownSavePanel

/// The Typst Save-As panel's name rule and types. No panel is ever shown.
@MainActor
final class TypstSavePanelTests: XCTestCase {
    func testTheAllowedTypesComeFromTheOpenGateExtensions() {
        let extensions = TypstSavePanel.allowedContentTypes.flatMap { $0.tags[.filenameExtension] ?? [] }
        XCTAssertEqual(extensions, URL.glossaTypstExtensions)
    }

    func testANameGetsTheTypExtension() {
        XCTAssertEqual(TypstSavePanel.fileName(for: "Untitled"), "Untitled.typ")
        XCTAssertEqual(TypstSavePanel.fileName(for: "Untitled 2"), "Untitled 2.typ")
        XCTAssertEqual(TypstSavePanel.fileName(for: "my paper"), "my paper.typ")
    }

    func testANameAlreadyEndingInTypIsKeptInAnyCase() {
        XCTAssertEqual(TypstSavePanel.fileName(for: "paper.typ"), "paper.typ")
        XCTAssertEqual(TypstSavePanel.fileName(for: "PAPER.TYP"), "PAPER.TYP")
    }

    func testAnotherExtensionIsNotMistakenForIt() {
        XCTAssertEqual(TypstSavePanel.fileName(for: "paper.md"), "paper.md.typ")
        XCTAssertEqual(TypstSavePanel.fileName(for: "paper.typst"), "paper.typst.typ")
        XCTAssertEqual(TypstSavePanel.fileName(for: "paper.typ.bak"), "paper.typ.bak.typ")
    }

    func testTheMarkdownRuleIsUntouched() {
        XCTAssertEqual(MarkdownSavePanel.markdownFileName(for: "notes"), "notes.md")
        XCTAssertEqual(MarkdownSavePanel.markdownFileName(for: "notes.markdown"), "notes.markdown")
    }
}
