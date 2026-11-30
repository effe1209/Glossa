import AppKit
import XCTest
@testable import ContentKind

final class ContentKindTests: XCTestCase {
    /// A new content kind must be added here on purpose: it forces a choice of icon and this
    /// list is the place the choice is reviewed.
    func testTheKindsAreExactlyTheseAndInThisOrder() {
        XCTAssertEqual(ContentKind.allCases, [.pdf, .markdown, .epub, .typst])
    }

    func testEveryKindHasADistinctNonEmptyIcon() {
        let names = ContentKind.allCases.map(\.tabIconSystemName)
        XCTAssertFalse(names.contains(""))
        XCTAssertEqual(Set(names).count, names.count, "two kinds share an icon: \(names)")
    }

    func testEveryIconIsASymbolThisSystemHas() {
        for kind in ContentKind.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: kind.tabIconSystemName, accessibilityDescription: nil),
                            "\(kind): \(kind.tabIconSystemName) is not an SF Symbol")
        }
    }

    func testTypstHasItsOwnIcon() {
        XCTAssertEqual(ContentKind.typst.tabIconSystemName, "t.square")
    }

    func testTheOtherIconsAreUnchanged() {
        XCTAssertEqual(ContentKind.pdf.tabIconSystemName, "doc.richtext")
        XCTAssertEqual(ContentKind.markdown.tabIconSystemName, "text.alignleft")
        XCTAssertEqual(ContentKind.epub.tabIconSystemName, "book.closed")
    }
}
