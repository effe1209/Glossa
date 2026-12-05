import XCTest
@testable import TypstEditor

final class TypstLineNumbersTests: XCTestCase {
    private func starts(_ s: String) -> [Int] { TypstLineNumbers.lineStarts(in: s as NSString) }

    func testEmptyTextHasOneLine() { XCTAssertEqual(starts(""), [0]) }
    func testLinesStartAfterEachNewline() { XCTAssertEqual(starts("ab\ncd\n\nx"), [0, 3, 6, 7]) }
    func testATrailingNewlineOpensAnEmptyLastLine() { XCTAssertEqual(starts("ab\n"), [0, 3]) }
    func testNoNewlineIsOneLine() { XCTAssertEqual(starts("abc"), [0]) }
    func testCRLFCountsOnce() { XCTAssertEqual(starts("a\r\nb"), [0, 3]) }

    func testNumberAtOffset() {
        let s = starts("ab\ncd\n\nx")
        XCTAssertEqual(TypstLineNumbers.number(at: 0, starts: s), 1)
        XCTAssertEqual(TypstLineNumbers.number(at: 2, starts: s), 1, "the newline belongs to its line")
        XCTAssertEqual(TypstLineNumbers.number(at: 3, starts: s), 2)
        XCTAssertEqual(TypstLineNumbers.number(at: 6, starts: s), 3, "the empty line")
        XCTAssertEqual(TypstLineNumbers.number(at: 7, starts: s), 4)
        XCTAssertEqual(TypstLineNumbers.number(at: 99, starts: s), 4, "past the end stays on the last line")
    }
}
