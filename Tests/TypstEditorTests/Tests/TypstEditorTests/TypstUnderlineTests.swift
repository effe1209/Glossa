import AppKit
import XCTest
@testable import TypstEditor

@MainActor
final class TypstUnderlineTests: XCTestCase {
    @MainActor
    private struct Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let scrollView: NSScrollView
        var textView: NSTextView { controller.textView! }

        init(text: String) {
            buffer = TypstBuffer(text: text, fidelity: .utf8LF)
            controller = TypstSourceEditorController(buffer: buffer)
            scrollView = controller.makeScrollView()
            scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            scrollView.layoutSubtreeIfNeeded()
            controller.highlighter.quickDelay = .milliseconds(5)
            controller.highlighter.fullDelay = .milliseconds(20)
            refresh(.empty)
        }

        func refresh(_ set: TypstUnderlineSet, text: String? = nil) {
            controller.update(scrollView, text: text ?? textView.string, fontSize: 14, topInset: 0, appearanceName: nil,
                              reveal: SourceLineReveal(line: 0, token: 0), underlines: set)
        }

        func underlined(at location: Int) -> Bool {
            guard let storage = textView.textStorage, location < storage.length else { return false }
            return storage.attribute(.underlineStyle, at: location, effectiveRange: nil) != nil
        }

        func color(at location: Int) -> NSColor? {
            textView.textStorage?.attribute(.underlineColor, at: location, effectiveRange: nil) as? NSColor
        }

        /// Every underlined location, as ranges.
        var underlinedLocations: [Int] { (0..<(textView.string as NSString).length).filter { underlined(at: $0) } }
    }

    private func set(_ generation: UInt64, _ marks: (Range<Int>, Bool)...) -> TypstUnderlineSet {
        TypstUnderlineSet(generation: generation, marks: marks.map { TypstDiagnosticMark(range: $0.0, isError: $0.1) })
    }

    // MARK: Drawing

    func testAnErrorAndAWarningGetTheirColors() {
        let rig = Rig(text: "abcdef ghijkl\n")
        rig.refresh(set(1, (0..<3, true), (7..<10, false)))
        XCTAssertEqual(rig.underlinedLocations, [0, 1, 2, 7, 8, 9])
        XCTAssertEqual(rig.color(at: 1), .systemRed)
        XCTAssertEqual(rig.color(at: 8), .systemYellow)
    }

    func testAnErrorWinsWhereTheyOverlap() {
        let rig = Rig(text: "abcdef\n")
        rig.refresh(set(1, (0..<4, false), (2..<6, true)))
        XCTAssertEqual(rig.color(at: 0), .systemYellow)
        XCTAssertEqual(rig.color(at: 3), .systemRed)
        XCTAssertEqual(rig.color(at: 5), .systemRed)
    }

    func testARangeWithNothingInItIsWidenedToACharacter() {
        let text = "abc" as NSString
        XCTAssertEqual(TypstDiagnosticUnderlines.visibleRange(of: 1..<1, in: text), NSRange(location: 1, length: 1))
        XCTAssertEqual(TypstDiagnosticUnderlines.visibleRange(of: 3..<3, in: text), NSRange(location: 2, length: 1), "at the end it takes the one before")
        XCTAssertEqual(TypstDiagnosticUnderlines.visibleRange(of: 2..<99, in: text), NSRange(location: 2, length: 1), "clamped to the text")
        XCTAssertNil(TypstDiagnosticUnderlines.visibleRange(of: 0..<0, in: "" as NSString))
        XCTAssertEqual(TypstDiagnosticUnderlines.visibleRange(of: 3..<4, in: "abc\n" as NSString), NSRange(location: 2, length: 1), "not a bare line break")
    }

    func testANewResultReplacesTheOldOne() {
        let rig = Rig(text: "abcdef\n")
        rig.refresh(set(1, (0..<2, true)))
        rig.refresh(set(2, (4..<6, true)))
        XCTAssertEqual(rig.underlinedLocations, [4, 5])
        rig.refresh(set(3))
        XCTAssertEqual(rig.underlinedLocations, [])
    }

    func testTheSameResultRedrawnDoesNothing() {
        let rig = Rig(text: "abcdef\n")
        rig.refresh(set(1, (0..<2, true)))
        // Someone clears one by hand; a redraw with the same generation must not bring it back.
        rig.textView.textStorage?.removeAttribute(.underlineStyle, range: NSRange(location: 0, length: 6))
        rig.refresh(set(1, (0..<2, true)))
        XCTAssertEqual(rig.underlinedLocations, [])
    }

    // MARK: Typing

    func testAnUnderlineMovesWithItsText() {
        let rig = Rig(text: "abcdef\n")
        rig.refresh(set(1, (2..<4, true)))
        rig.textView.insertText("XYZ", replacementRange: NSRange(location: 0, length: 0))
        // The result still carries the old ranges (the view is redrawn per key): they must not be re-applied.
        rig.refresh(set(1, (2..<4, true)))
        XCTAssertEqual(rig.underlinedLocations, [5, 6])
        XCTAssertEqual(rig.textView.string, "XYZabcdef\n")
    }

    func testANewCharacterNextToAnUnderlineIsNotUnderlined() {
        let rig = Rig(text: "abcdef\n")
        rig.refresh(set(1, (2..<4, true)))
        rig.textView.insertText("Q", replacementRange: NSRange(location: 4, length: 0))
        XCTAssertEqual(rig.underlinedLocations, [2, 3])
        rig.textView.insertText("R", replacementRange: NSRange(location: 3, length: 0))
        XCTAssertFalse(rig.underlined(at: 3), "typed inside, still plain until the next result")
    }

    func testTheNextResultAfterTypingDrawsFreshRanges() {
        let rig = Rig(text: "abcdef\n")
        rig.refresh(set(1, (2..<4, true)))
        rig.textView.insertText("XY", replacementRange: NSRange(location: 0, length: 0))
        rig.refresh(set(2, (4..<6, true)))
        XCTAssertEqual(rig.underlinedLocations, [4, 5])
    }

    // MARK: Undo and reload

    func testUndoRemovesTheUnderlinesAndTheStaleResultStaysOff() {
        let rig = Rig(text: "abcdef\n")
        rig.refresh(set(1, (2..<4, true)))
        rig.textView.insertText("XY", replacementRange: NSRange(location: 0, length: 0))
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.underlinedLocations, [])
        rig.refresh(set(1, (2..<4, true)))
        XCTAssertEqual(rig.underlinedLocations, [], "the old result does not come back on a redraw")
        rig.refresh(set(2, (0..<1, true)))
        XCTAssertEqual(rig.underlinedLocations, [0], "a new one does")
    }

    func testAReloadRemovesTheUnderlinesAndDropsTheResultHandedInWithIt() {
        let rig = Rig(text: "abcdef\n")
        rig.refresh(set(1, (2..<4, true)))
        rig.refresh(set(2, (0..<3, true)), text: "something else\n")
        XCTAssertEqual(rig.textView.string, "something else\n")
        XCTAssertEqual(rig.underlinedLocations, [], "its ranges were made for other text")
        rig.refresh(set(2, (0..<3, true)))
        XCTAssertEqual(rig.underlinedLocations, [], "and it does not come back on a redraw")
        rig.refresh(set(3, (0..<3, true)))
        XCTAssertEqual(rig.underlinedLocations, [0, 1, 2], "the next result is drawn")
    }

    // MARK: Nothing else moves

    func testUnderliningNeverTouchesTheBufferTheSelectionOrTheUndoStack() {
        let rig = Rig(text: "abcdef\n")
        rig.textView.setSelectedRange(NSRange(location: 3, length: 2))
        rig.refresh(set(1, (0..<6, true)))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 3, length: 2))
        XCTAssertEqual(rig.buffer.text, "abcdef\n")
        XCTAssertFalse(rig.buffer.isDirty)
        XCTAssertFalse(rig.buffer.undo.manager.canUndo)
    }

    func testSyntaxColorsAndUnderlinesLiveTogether() async {
        let rig = Rig(text: "#let x = 1\n")
        await rig.controller.highlighter.waitUntilIdle()
        rig.refresh(set(1, (0..<4, true)))
        await rig.controller.highlighter.waitUntilIdle()
        let color = rig.textView.textStorage?.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor
        XCTAssertNotNil(color)
        XCTAssertNotEqual(color, .labelColor, "still colored as a keyword")
        XCTAssertTrue(rig.underlined(at: 1))
        // A recolor of the line does not drop the underline.
        rig.textView.insertText("a", replacementRange: NSRange(location: 9, length: 0))
        await rig.controller.highlighter.waitUntilIdle()
        XCTAssertTrue(rig.underlined(at: 1))
    }
}
