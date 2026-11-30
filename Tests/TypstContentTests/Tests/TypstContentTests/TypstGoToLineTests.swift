import XCTest
@testable import TypstContent

final class TypstGoToLineTests: XCTestCase {
    func testLinesAreCountedAsTheEditorShowsThem() {
        XCTAssertEqual(TypstGoToLine.lineCount(in: ""), 1, "an empty document has a first line")
        XCTAssertEqual(TypstGoToLine.lineCount(in: "one"), 1)
        XCTAssertEqual(TypstGoToLine.lineCount(in: "one\ntwo"), 2)
        XCTAssertEqual(TypstGoToLine.lineCount(in: "one\ntwo\n"), 2, "no line after the last line break")
        XCTAssertEqual(TypstGoToLine.lineCount(in: "\n"), 1)
        XCTAssertEqual(TypstGoToLine.lineCount(in: "a\n\nb"), 3, "a blank line counts")
        XCTAssertEqual(TypstGoToLine.lineCount(in: "a\n\n"), 2)
    }

    func testEmojiAndAccentsDoNotChangeTheCount() {
        XCTAssertEqual(TypstGoToLine.lineCount(in: "😀 é\n😀\n😀"), 3)
    }

    func testAnExistingLineIsAccepted() {
        let text = "a\nb\nc\n"
        for line in 1...3 { XCTAssertNil(TypstGoToLine.problem(with: line, in: text), "line \(line)") }
        XCTAssertNil(TypstGoToLine.problem(with: 1, in: ""))
    }

    func testALineThatDoesNotExistGetsTheRangeInTheMessage() {
        XCTAssertEqual(TypstGoToLine.problem(with: 0, in: "a\nb"), "Line must be between 1 and 2.")
        XCTAssertEqual(TypstGoToLine.problem(with: -4, in: "a\nb"), "Line must be between 1 and 2.")
        XCTAssertEqual(TypstGoToLine.problem(with: 3, in: "a\nb"), "Line must be between 1 and 2.")
        XCTAssertEqual(TypstGoToLine.problem(with: 4, in: "a\nb\n"), "Line must be between 1 and 2.")
        XCTAssertEqual(TypstGoToLine.problem(with: 2, in: ""), "Line must be between 1 and 1.")
    }
}
