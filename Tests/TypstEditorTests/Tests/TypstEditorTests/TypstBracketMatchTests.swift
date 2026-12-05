import XCTest
@testable import TypstEditor

final class TypstBracketMatchTests: XCTestCase {
    private func pair(_ text: String, at index: Int) -> [Int]? {
        TypstBracketMatch.pair(in: text as NSString, at: index).map { [$0.0.location, $0.1.location] }
    }
    private func caret(_ text: String, _ at: Int, length: Int = 0) -> [Int]? {
        TypstBracketMatch.pair(in: text as NSString, caret: NSRange(location: at, length: length)).map { [$0.0.location, $0.1.location] }
    }

    func testAnOpenerFindsItsCloser() { XCTAssertEqual(pair("f(a)", at: 1), [1, 3]) }
    func testACloserFindsItsOpener() { XCTAssertEqual(pair("f(a)", at: 3), [1, 3]) }
    func testNestingIsCounted() {
        XCTAssertEqual(pair("((a)(b))", at: 0), [0, 7])
        XCTAssertEqual(pair("((a)(b))", at: 7), [0, 7])
        XCTAssertEqual(pair("((a)(b))", at: 4), [4, 6])
    }
    func testEachKindIsCountedOnItsOwn() {
        XCTAssertEqual(pair("([)]", at: 0), [0, 2], "the square pair does not hide the round one")
        XCTAssertEqual(pair("{ [ ( ) ] }", at: 0), [0, 10])
    }
    func testNoPartnerMeansNil() {
        XCTAssertNil(pair("f(a", at: 1))
        XCTAssertNil(pair("a)", at: 1))
        XCTAssertNil(pair("abc", at: 1))
        XCTAssertNil(pair("abc", at: 9))
    }
    func testEscapedBracketsAreNotCounted() {
        XCTAssertEqual(pair(#"(a\)b)"#, at: 0), [0, 5])
        XCTAssertNil(pair(#"\(a)"#, at: 1), "an escaped bracket is itself not one")
        XCTAssertEqual(pair(#"(a\\)"#, at: 0), [0, 4], "two backslashes escape each other")
    }
    func testAnEscapedOpenerIsSkippedWhenSearchingBackwards() {
        XCTAssertEqual(pair(#"(x\()"#, at: 4), [0, 4])
    }
    func testAnEvenRunOfBackslashesDoesNotEscape() {
        XCTAssertEqual(pair(#"\\(a)"#, at: 2), [2, 4])
    }

    func testAcrossLines() { XCTAssertEqual(pair("{\n  a\n}", at: 0), [0, 6]) }

    func testTheCaretPrefersTheBracketBeforeIt() {
        XCTAssertEqual(caret("(a)(b)", 3), [0, 2], "after the first closer")
        XCTAssertEqual(caret("(a)", 0), [0, 2], "before an opener")
        XCTAssertEqual(caret("(a)", 3), [0, 2], "after a closer")
        XCTAssertEqual(caret("(a)", 2), [0, 2], "right before a closer")
        XCTAssertNil(caret("(ab)", 2), "between two letters, no bracket beside the caret")
    }
    func testASelectionShowsNothing() { XCTAssertNil(caret("(a)", 0, length: 2)) }
}
