import AppKit
import XCTest
@testable import TypstEditor

/// T4.8: Return inside a list.
final class TypstListContinuationRulesTests: XCTestCase {
    /// `|` marks the caret (or `[` and `]` a selection); nil when the rule has nothing to say.
    private func ret(_ fixture: String) -> (text: String, caret: Int)? {
        var text = fixture, selection = NSRange()
        if let open = fixture.range(of: "["), let close = fixture.range(of: "]") {
            let sel = String(fixture[open.upperBound..<close.lowerBound])
            text = fixture.replacingCharacters(in: close, with: "").replacingCharacters(in: open, with: "")
            selection = NSRange(location: (String(fixture[..<open.lowerBound]) as NSString).length, length: (sel as NSString).length)
        } else {
            let parts = fixture.components(separatedBy: "|")
            text = parts[0] + parts[1]
            selection = NSRange(location: (parts[0] as NSString).length, length: 0)
        }
        guard let edit = TypstListContinuation.newline(in: text as NSString, selection: selection) else { return nil }
        let out = (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
        return (out, edit.selection.location)
    }

    func testDashItemContinues() {
        let r = ret("- one|")!
        XCTAssertEqual(r.text, "- one\n- "); XCTAssertEqual(r.caret, 8)
    }
    func testPlusItemAndIndentAreKept() {
        XCTAssertEqual(ret("  + one|")!.text, "  + one\n  + ")
        XCTAssertEqual(ret("\t- one|")!.text, "\t- one\n\t- ")
    }
    func testNumberedItemCounts() {
        XCTAssertEqual(ret("9. nine|")!.text, "9. nine\n10. ")
        XCTAssertEqual(ret("1.  two spaces|")!.text, "1.  two spaces\n2.  ")
    }
    func testSplitInTheMiddleMovesTheRest() {
        let r = ret("- ab|cd")!
        XCTAssertEqual(r.text, "- ab\n- cd"); XCTAssertEqual(r.caret, 7)
    }
    func testEmptyItemLeavesTheList() {
        let r = ret("- one\n- |")!
        XCTAssertEqual(r.text, "- one\n"); XCTAssertEqual(r.caret, 6)
        XCTAssertEqual(ret("  3. |")!.text, "")
        XCTAssertEqual(ret("- one\n-  | \nnext")!.text, "- one\n\nnext")
    }
    func testSelectionIsReplacedAndNeverExits() {
        XCTAssertEqual(ret("- a[bc]d")!.text, "- a\n- d")
        XCTAssertEqual(ret("- [x]")!.text, "- \n- ", "a selection in an item is not an empty item")
    }
    func testNonListLinesAreLeftAlone() {
        XCTAssertNil(ret("plain|"))
        XCTAssertNil(ret("-no space|"))
        XCTAssertNil(ret("1.5 is a number|"))
        XCTAssertNil(ret("= - heading|"))
        XCTAssertNil(ret("|- one"), "caret before the marker")
        XCTAssertNil(ret("-| one"), "caret inside the marker")
    }
    func testBracketsStayWithTheAutoEdit() {
        XCTAssertNil(ret("- #f(|)"))
        XCTAssertNil(ret("- #let x = {|"))
    }
    func testOffsetsAreUTF16() {
        let r = ret("- 😀 hi|")!
        XCTAssertEqual(r.text, "- 😀 hi\n- ")
        XCTAssertEqual(r.caret, ("- 😀 hi\n- " as NSString).length)
    }
}

/// In the real text view.
@MainActor
final class TypstListContinuationInViewTests: XCTestCase {
    private func rig(_ text: String, caret: Int) -> (TypstBuffer, TypstSourceEditorController, NSWindow) {
        let buffer = TypstBuffer(text: text, fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        let scrollView = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        controller.highlighter.quickDelay = .seconds(100); controller.highlighter.fullDelay = .seconds(100)
        controller.update(scrollView, text: text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
        window.makeFirstResponder(controller.textView!)
        controller.textView!.setSelectedRange(NSRange(location: caret, length: 0))
        return (buffer, controller, window)
    }

    func testReturnContinuesTheListAsOneUndoStep() {
        let (buffer, controller, window) = rig("- one", caret: 5)
        _ = window
        controller.textView!.insertNewline(nil)
        XCTAssertEqual(controller.textView!.string, "- one\n- ")
        XCTAssertEqual(buffer.text, "- one\n- ")
        XCTAssertEqual(controller.textView!.selectedRange(), NSRange(location: 8, length: 0))
        buffer.undo.manager.undo()
        XCTAssertEqual(controller.textView!.string, "- one")
    }

    func testReturnOnAnEmptyItemEndsTheListAndUndoBringsTheMarkerBack() {
        let (buffer, controller, window) = rig("- one\n- ", caret: 8)
        _ = window
        controller.textView!.insertNewline(nil)
        XCTAssertEqual(controller.textView!.string, "- one\n")
        buffer.undo.manager.undo()
        XCTAssertEqual(controller.textView!.string, "- one\n- ")
    }

    func testOutsideAListReturnIsTheUsualOne() {
        let (_, controller, window) = rig("  text", caret: 6)
        _ = window
        controller.textView!.insertNewline(nil)
        XCTAssertEqual(controller.textView!.string, "  text\n  ")
    }
}
