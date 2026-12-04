import CoreGraphics
import XCTest
@testable import TypstEditor

/// T5.1: from a click in the preview to a selection in the source, as pure rules.
final class TypstSourceJumpTests: XCTestCase {
    func testADoubleClickOrACommandClickAsksForTheSource() {
        XCTAssertTrue(TypstSourceJump.isJumpGesture(clickCount: 2, commandDown: false))
        XCTAssertTrue(TypstSourceJump.isJumpGesture(clickCount: 1, commandDown: true))
        XCTAssertTrue(TypstSourceJump.isJumpGesture(clickCount: 2, commandDown: true))
        XCTAssertFalse(TypstSourceJump.isJumpGesture(clickCount: 1, commandDown: false))
        XCTAssertFalse(TypstSourceJump.isJumpGesture(clickCount: 3, commandDown: false), "a triple click selects a line: not ours")
    }

    func testPDFPointsBecomePointsFromTheTopLeft() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
        let p = TypstSourceJump.typstPoint(forPDFPoint: CGPoint(x: 50, y: 100), pageBounds: bounds)
        XCTAssertEqual(p.x, 50)
        XCTAssertEqual(p.y, 500, "100 points above the bottom is 500 below the top")
        let top = TypstSourceJump.typstPoint(forPDFPoint: CGPoint(x: 0, y: 600), pageBounds: bounds)
        XCTAssertEqual(top.y, 0)
    }

    func testAPageWhoseBoxDoesNotStartAtTheOriginIsReadFromItsOwnCorner() {
        let bounds = CGRect(x: 10, y: 20, width: 300, height: 500)
        let p = TypstSourceJump.typstPoint(forPDFPoint: CGPoint(x: 110, y: 120), pageBounds: bounds)
        XCTAssertEqual(p.x, 100)
        XCTAssertEqual(p.y, 400)
    }

    // MARK: What the source selects

    private func word(_ text: String, _ offset: Int) -> String? {
        TypstSourceJump.range(in: text, offset: offset).map { (text as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
    }

    func testOnAWordItSelectsTheWholeWord() {
        XCTAssertEqual(word("= Hello world", 2), "Hello")
        XCTAssertEqual(word("= Hello world", 4), "Hello", "from the middle")
        XCTAssertEqual(word("= Hello world", 8), "world")
        XCTAssertEqual(word("snake_case and 42", 3), "snake_case")
        XCTAssertEqual(word("snake_case and 42", 15), "42")
    }

    func testJustAfterAWordItIsStillThatWord() {
        XCTAssertEqual(word("= Hello world", 7), "Hello", "at the end of `Hello`, the space after")
        XCTAssertEqual(word("end", 3), "end", "at the very end of the text")
    }

    func testNotOnAWordItSelectsTheLine() {
        XCTAssertEqual(word("a\n  - - -  \nb", 5), "  - - -  ")
        XCTAssertEqual(word("one\n**\ntwo", 4), "**", "on punctuation with nothing around it")
    }

    func testAnEmptyLineIsAPlaceForTheCaret() {
        XCTAssertEqual(TypstSourceJump.range(in: "a\n\nb", offset: 2), 2..<2)
        XCTAssertEqual(TypstSourceJump.range(in: "", offset: 0), 0..<0)
    }

    func testTheLineDoesNotTakeItsLineBreak() {
        let r = TypstSourceJump.range(in: "x\n  ++  \nz", offset: 4)
        XCTAssertEqual(r, 2..<8)
        XCTAssertEqual(TypstSourceJump.range(in: "x\r\n  ++  \r\nz", offset: 5), 3..<9, "nor a CRLF")
    }

    func testOutOfRangeOffsetsSelectNothing() {
        XCTAssertNil(TypstSourceJump.range(in: "abc", offset: 4))
        XCTAssertNil(TypstSourceJump.range(in: "abc", offset: -1))
    }

    func testOffsetsAreUTF16AroundEmojiAndAccents() {
        let text = "😀 città"
        XCTAssertEqual(TypstSourceJump.range(in: text, offset: 3), 3..<8, "after the emoji and the space: `città`")
        XCTAssertEqual(word(text, 0), "😀 città", "an emoji is not a word: the line")
    }
}
