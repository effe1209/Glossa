import CoreGraphics
import XCTest
@testable import TypstEditor

/// T5.2: from the cursor in the source to a place in the preview, as pure rules.
final class TypstPreviewRevealTests: XCTestCase {
    /// `|` marks the cursor.
    private func candidates(_ fixture: String, reach: Int = TypstPreviewReveal.reach) -> [Int] {
        let parts = fixture.components(separatedBy: "|")
        let text = parts[0] + parts[1]
        return TypstPreviewReveal.candidateOffsets(in: text, cursor: (parts[0] as NSString).length, reach: reach)
    }

    func testTheCursorComesFirstThenItsLinesFirstCharacter() {
        // "  hello world": the cursor at 6 (in `hello`), the line's text begins at 2.
        XCTAssertEqual(Array(candidates("  hel|lo world").prefix(2)), [5, 2])
    }

    func testACursorAlreadyAtTheLinesFirstCharacterIsAskedOnce() {
        XCTAssertEqual(candidates("|word"), [0])
        XCTAssertEqual(candidates("  |word"), [2])
    }

    func testLinesAroundComeNearestFirstAboveBeforeBelow() {
        // line starts: "aa"@0, "bb"@3, "cc"@6, "dd"@9, "ee"@12; the cursor is in `cc`.
        XCTAssertEqual(candidates("aa\nbb\n|cc\ndd\nee"), [6, 3, 9, 0, 12])
    }

    func testBlankLinesAreNotAskedAbout() {
        // The cursor is on the blank line; the text above begins at 0, the text below at 5.
        XCTAssertEqual(candidates("abc\n|\n  de"), [4, 0, 7])
        XCTAssertEqual(candidates("a\n   \n|\nb"), [6, 7, 0], "a line of spaces counts as blank; the line below is nearer than the one two above")
    }

    func testALineIndentedWithTabsBeginsAfterThem() {
        XCTAssertEqual(Array(candidates("\t\tab|c").prefix(2)), [4, 2], "the text begins after both tabs")
        XCTAssertEqual(candidates("a\n\t \t\n|\nb"), [6, 7, 0], "tabs and spaces alone are a blank line")
    }

    func testAnEmptyTextOnlyAsksAboutTheCursor() {
        XCTAssertEqual(candidates("|"), [0])
    }

    func testTheCursorOnTheLastEmptyLineAfterALineBreak() {
        XCTAssertEqual(candidates("abc\n|"), [4, 0])
    }

    func testTheReachBoundsHowFarItLooks() {
        XCTAssertEqual(candidates("a\nb\n|c\nd\ne", reach: 1), [4, 2, 6])
        XCTAssertEqual(candidates("a\nb\n|c\nd\ne", reach: 0), [4])
        XCTAssertEqual(candidates("a\nb\nc\nd\ne\nf\ng\nh|\ni\nj\nk\nl\nm\nn\no\np\nq\nr\ns\nt\n").count, 1 + 1 + 7 + TypstPreviewReveal.reach,
                       "the cursor, its line, the 7 lines above it, and at most `reach` below")
    }

    func testNoRepeatsAndNothingOutOfRange() {
        for fixture in ["a|\nb", "|a\n\n\nb", "x\n|"] {
            let c = candidates(fixture)
            XCTAssertEqual(Set(c).count, c.count, fixture)
        }
        XCTAssertEqual(TypstPreviewReveal.candidateOffsets(in: "abc", cursor: 9), [])
        XCTAssertEqual(TypstPreviewReveal.candidateOffsets(in: "abc", cursor: -1), [])
    }

    func testOffsetsAreUTF16AfterEmoji() {
        XCTAssertEqual(candidates("😀 ab\n|cd"), [6, 0, 6].reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } })
        XCTAssertEqual(Array(candidates("😀 a|b").prefix(2)), [4, 0], "the emoji is two units: `a` is at 3, the cursor at 4")
    }

    func testCRLFLineEndsAreLineEnds() {
        XCTAssertEqual(candidates("ab\r\n|cd\r\nef"), [4, 0, 8])
    }

    // MARK: Where the preview lands

    func testTheTargetEndsInTheMiddleOfTheView() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
        // 100 points down from the top is 500 up from the bottom; a view 300 tall puts 150 more above it.
        let p = TypstPreviewReveal.landingPoint(typstY: 100, pageBounds: bounds, visibleHeight: 300)
        XCTAssertEqual(p.y, 650)
        XCTAssertEqual(p.x, 0)
    }

    func testAPageWhoseBoxDoesNotStartAtTheOriginIsReadFromItsOwnCorner() {
        let bounds = CGRect(x: 10, y: 20, width: 300, height: 500)
        let p = TypstPreviewReveal.landingPoint(typstY: 0, pageBounds: bounds, visibleHeight: 100)
        XCTAssertEqual(p.y, 570, "the page's top is 520; half the view more")
        XCTAssertEqual(p.x, 10)
    }

    func testAZeroHeightViewLandsOnTheTargetItself() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertEqual(TypstPreviewReveal.landingPoint(typstY: 40, pageBounds: bounds, visibleHeight: 0).y, 60)
    }
}
