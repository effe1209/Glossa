import XCTest
@testable import NewDocumentKind

@MainActor
private final class RecordingCreator: NewDocumentCreating {
    var calls: [String] = []
    func newMarkdownDocument() { calls.append("markdown") }
    func newTypstDocument() { calls.append("typst") }
}

@MainActor
final class NewDocumentKindTests: XCTestCase {
    func testTheKindsAreOfferedInOrderWithTypstBesideMarkdown() {
        XCTAssertEqual(NewDocumentKind.allCases, [.markdown, .typst])
    }

    func testTheButtonTitles() {
        XCTAssertEqual(NewDocumentKind.markdown.buttonTitle, "New Markdown")
        XCTAssertEqual(NewDocumentKind.typst.buttonTitle, "New Typst")
    }

    func testTheMenuTitlesAreTheButtonTitlesWithDocument() {
        for kind in NewDocumentKind.allCases {
            XCTAssertEqual(kind.menuTitle, kind.buttonTitle + " Document", "File ▸ New and the buttons name the same thing")
        }
    }

    func testEveryKindHasItsOwnIconAndTitles() {
        XCTAssertEqual(Set(NewDocumentKind.allCases.map(\.systemImage)).count, NewDocumentKind.allCases.count)
        XCTAssertEqual(Set(NewDocumentKind.allCases.map(\.buttonTitle)).count, NewDocumentKind.allCases.count)
        XCTAssertEqual(Set(NewDocumentKind.allCases.map(\.menuTitle)).count, NewDocumentKind.allCases.count)
    }

    func testEachKindCreatesItsOwnDocumentExactlyOnce() {
        for kind in NewDocumentKind.allCases {
            let creator = RecordingCreator()
            kind.create(in: creator)
            XCTAssertEqual(creator.calls, [kind == .markdown ? "markdown" : "typst"])
        }
    }

    func testCreatingEveryKindInTurnReachesBothCreators() {
        let creator = RecordingCreator()
        NewDocumentKind.allCases.forEach { $0.create(in: creator) }
        XCTAssertEqual(creator.calls, ["markdown", "typst"])
    }
}
