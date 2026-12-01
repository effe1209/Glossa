import AppKit
import XCTest
@testable import TypstEditor

/// Pressing Return must not make the view jump or the text under the caret move. Two things did: the text view
/// scrolled by half its height when the caret went past the bottom edge, and every pass of the coloring
/// (attributes of the text storage) made TextKit re-estimate the line heights, which moved the caret's line.
@MainActor
final class TypstReturnScrollTests: XCTestCase {
    @MainActor
    private struct Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let scrollView: NSScrollView
        let window: NSWindow
        var textView: NSTextView { controller.textView! }
        var origin: CGFloat { scrollView.contentView.bounds.origin.y }
        private(set) var generation: UInt64 = 1

        init() {
            let text = (0..<400).map { "#let value\($0) = \"text \($0)\" // comment $x^2$ *s*" }.joined(separator: "\n") + "\n"
            buffer = TypstBuffer(text: text, fidelity: .utf8LF)
            controller = TypstSourceEditorController(buffer: buffer)
            scrollView = controller.makeScrollView()
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = scrollView
            scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            scrollView.layoutSubtreeIfNeeded()
            controller.highlighter.quickDelay = .milliseconds(30)
            controller.highlighter.fullDelay = .milliseconds(120)
            redraw()
        }

        /// What SwiftUI does on every change: hands the editor the buffer's text and the latest diagnostics.
        mutating func redraw(newResult: Bool = false) {
            if newResult { generation += 1 }
            controller.update(scrollView, text: buffer.text, fontSize: 14, topInset: 0, appearanceName: nil,
                              reveal: SourceLineReveal(line: 0, token: 0),
                              underlines: TypstUnderlineSet(generation: generation, marks: [TypstDiagnosticMark(range: 10..<20, isError: true)]))
        }

        /// Puts the caret on the last line that is fully visible.
        func caretOnLastVisibleLine() {
            controller.reveal(line: 200, in: scrollView)
            let visible = textView.visibleRect
            let index = textView.characterIndexForInsertion(at: NSPoint(x: 100, y: visible.maxY - 20))
            let line = (textView.string as NSString).lineRange(for: NSRange(location: index, length: 0))
            textView.setSelectedRange(NSRange(location: line.location, length: 0))
            window.makeFirstResponder(textView)
        }
    }

    func testReturnAtTheBottomMovesTheViewByLinesNotByHalfAScreen() async throws {
        var rig = Rig()
        await rig.controller.highlighter.waitUntilIdle()
        rig.caretOnLastVisibleLine()
        try await Task.sleep(for: .milliseconds(250))
        let lineHeight: CGFloat = 16
        var steps: [CGFloat] = []
        for _ in 0..<6 {
            let before = rig.origin
            rig.textView.insertNewline(nil)
            rig.redraw()
            try await Task.sleep(for: .milliseconds(100))
            rig.redraw(newResult: true)           // a compile result arrives
            try await Task.sleep(for: .milliseconds(300))   // the coloring runs
            steps.append(rig.origin - before)
        }
        // The first Return brings the caret to the margin (a few lines); every other one is one line.
        XCTAssertLessThanOrEqual(steps[0], lineHeight * 5, "\(steps)")
        for step in steps.dropFirst() {
            XCTAssertEqual(step, lineHeight, accuracy: 4, "one line per Return, not more: \(steps)")
        }
    }

    func testReturnInTheMiddleOfTheViewDoesNotScrollAtAll() async throws {
        var rig = Rig()
        await rig.controller.highlighter.waitUntilIdle()
        rig.controller.reveal(line: 200, in: rig.scrollView)
        try await Task.sleep(for: .milliseconds(200))
        let visible = rig.textView.visibleRect
        let index = rig.textView.characterIndexForInsertion(at: NSPoint(x: 100, y: visible.midY))
        let line = (rig.textView.string as NSString).lineRange(for: NSRange(location: index, length: 0))
        rig.textView.setSelectedRange(NSRange(location: line.location, length: 0))
        rig.window.makeFirstResponder(rig.textView)
        let before = rig.origin
        for _ in 0..<3 {
            rig.textView.insertNewline(nil)
            rig.redraw(newResult: true)
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(rig.origin, before, accuracy: 0.5)
    }

    // MARK: The pure rule

    func testAnAlreadyVisibleTargetDoesNotMoveTheView() {
        let origin = TypstSourceTextView.minimalOriginY(target: NSRect(x: 0, y: 500, width: 100, height: 16),
                                                        visibleTop: 400, visibleBottom: 800, currentOriginY: 400, contextLines: 3)
        XCTAssertEqual(origin, 400)
    }

    func testATargetBelowScrollsJustEnoughToKeepContext() {
        let origin = TypstSourceTextView.minimalOriginY(target: NSRect(x: 0, y: 790, width: 100, height: 16),
                                                        visibleTop: 400, visibleBottom: 800, currentOriginY: 400, contextLines: 3)
        XCTAssertEqual(origin, 400 + (806 + 48 - 800), "its bottom ends three lines above the edge")
    }

    func testATargetAboveScrollsJustEnoughToKeepContext() {
        let origin = TypstSourceTextView.minimalOriginY(target: NSRect(x: 0, y: 390, width: 100, height: 16),
                                                        visibleTop: 400, visibleBottom: 800, currentOriginY: 400, contextLines: 3)
        XCTAssertEqual(origin, 400 + (390 - 48 - 400))
    }

    func testAFewLinesViewKeepsWhatContextFits() {
        // A band of 40 pt, line of 16: three lines of margin would not fit; the margin shrinks.
        let origin = TypstSourceTextView.minimalOriginY(target: NSRect(x: 0, y: 120, width: 100, height: 16),
                                                        visibleTop: 0, visibleBottom: 40, currentOriginY: 0, contextLines: 3)
        XCTAssertEqual(origin, 120 + 16 + 12 - 40, "margin of (40-16)/2")
    }

    // MARK: Rendering attributes travel with the text

    func testRenderingDecorationsMoveWithTheirTextAndAreNotInheritedAtTheEdges() {
        let buffer = TypstBuffer(text: "0123456789ABCDEFGHIJ\n", fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        let scrollView = controller.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
        let view = controller.textView!
        view.addRenderingAttributes([.underlineStyle: 1], over: NSRange(location: 10, length: 5))
        func marked() -> [Int] { (0..<(view.string as NSString).length).filter { view.renderingAttribute(.underlineStyle, at: $0) != nil } }
        XCTAssertEqual(marked(), [10, 11, 12, 13, 14])
        view.insertText("XX", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(marked(), [12, 13, 14, 15, 16], "an insertion before moves it along")
        view.insertText("Q", replacementRange: NSRange(location: 17, length: 0))
        XCTAssertEqual(marked(), [12, 13, 14, 15, 16], "typing right after it does not extend it")
        view.insertText("R", replacementRange: NSRange(location: 12, length: 0))
        XCTAssertFalse(marked().contains(12), "typing right before it does not extend it either")
        XCTAssertEqual(marked(), [13, 14, 15, 16, 17])
    }
}
