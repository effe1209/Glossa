import AppKit
import XCTest
@testable import TypstEditor

@MainActor
final class TypstSourceEditorTests: XCTestCase {
    @MainActor
    private struct Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let scrollView: NSScrollView
        var textView: NSTextView { controller.textView! }

        init(text: String = "", size: NSSize = NSSize(width: 500, height: 300)) {
            buffer = TypstBuffer(text: text, fidelity: .utf8LF)
            controller = TypstSourceEditorController(buffer: buffer)
            scrollView = controller.makeScrollView()
            scrollView.frame = NSRect(origin: .zero, size: size)
            scrollView.layoutSubtreeIfNeeded()
            refresh()
        }

        func refresh(reveal: SourceLineReveal = SourceLineReveal(line: 0, token: 0),
                     selection: TypstSelectionRequest = TypstSelectionRequest(range: nil, token: 0)) {
            controller.update(scrollView, text: buffer.text, fontSize: 14, topInset: 0,
                              appearanceName: nil, reveal: reveal, selection: selection)
        }
    }

    private func type(_ string: String, into rig: Rig, at location: Int? = nil) {
        let view = rig.textView
        let at = location ?? (view.string as NSString).length
        view.insertText(string, replacementRange: NSRange(location: at, length: 0))
    }

    func testTheViewStartsOnTheBuffersText() {
        let rig = Rig(text: "= Title\nbody\n")
        XCTAssertEqual(rig.textView.string, "= Title\nbody\n")
        XCTAssertFalse(rig.buffer.isDirty)
    }

    func testItIsPlainMonospacedSourceWithNoAutomaticRewriting() {
        let rig = Rig()
        let view = rig.textView
        XCTAssertFalse(view.isRichText)
        XCTAssertTrue(view.allowsUndo)
        XCTAssertFalse(view.isAutomaticQuoteSubstitutionEnabled)
        XCTAssertFalse(view.isAutomaticDashSubstitutionEnabled)
        XCTAssertFalse(view.isAutomaticTextReplacementEnabled)
        XCTAssertFalse(view.isAutomaticSpellingCorrectionEnabled)
        XCTAssertFalse(view.isAutomaticLinkDetectionEnabled)
        XCTAssertFalse(view.isContinuousSpellCheckingEnabled)
        XCTAssertTrue(view.font?.isFixedPitch ?? false)
        XCTAssertNotNil(view.textLayoutManager, "stays on TextKit 2")
    }

    func testTypingReachesTheBuffer() {
        let rig = Rig(text: "abc")
        type("def", into: rig)
        XCTAssertEqual(rig.buffer.text, "abcdef")
        XCTAssertTrue(rig.buffer.isDirty)
    }

    func testTypedQuotesAndDashesStayLiteral() {
        let rig = Rig()
        type("\"a\" -- b", into: rig)
        XCTAssertEqual(rig.buffer.text, "\"a\" -- b")
    }

    func testUndoAndRedoGoThroughTheBuffersOwnManager() {
        let rig = Rig(text: "abc")
        XCTAssertTrue(rig.controller.undoManager(for: rig.textView) === rig.buffer.undo.manager)
        XCTAssertTrue(rig.textView.undoManager === rig.buffer.undo.manager)

        type("def", into: rig)
        let manager = rig.buffer.undo.manager
        XCTAssertTrue(manager.canUndo)
        manager.undo()
        XCTAssertEqual(rig.textView.string, "abc")
        XCTAssertEqual(rig.buffer.text, "abc")
        XCTAssertFalse(rig.buffer.isDirty, "undo back to the saved text is clean again")
        XCTAssertTrue(manager.canRedo)
        manager.redo()
        XCTAssertEqual(rig.buffer.text, "abcdef")
        XCTAssertTrue(rig.buffer.isDirty)
    }

    func testAnOutsideChangeReachesTheViewAndKeepsTheCursorInRange() {
        let rig = Rig(text: "0123456789")
        rig.textView.setSelectedRange(NSRange(location: 8, length: 0))
        rig.buffer.replaceText("abc")
        rig.refresh()
        XCTAssertEqual(rig.textView.string, "abc")
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 3, length: 0))
    }

    func testAnUpdateWithUnchangedTextLeavesSelectionAlone() {
        let rig = Rig(text: "0123456789")
        rig.textView.setSelectedRange(NSRange(location: 2, length: 3))
        rig.refresh()
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 2, length: 3))
    }

    func testThePastedLineEndingsAreNormalizedInTheBufferNotTheFile() {
        let rig = Rig()
        rig.buffer.replaceText("a\r\nb")
        XCTAssertEqual(rig.buffer.text, "a\nb")
        rig.refresh()
        XCTAssertEqual(rig.textView.string, "a\nb")
    }

    // MARK: Reveal

    private var longText: String { (0..<200).map { "line \($0)\n" }.joined() }

    func testRevealPutsTheCursorOnTheLineAndScrollsToIt() {
        let rig = Rig(text: longText)
        let start = (longText as NSString).range(of: "line 100\n").location
        rig.refresh(reveal: SourceLineReveal(line: 100, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: start, length: 0))
        XCTAssertGreaterThan(rig.scrollView.contentView.bounds.origin.y, 100,
                             "the view scrolled down to the line")
    }

    func testRevealOfTheSameLineNeedsANewToken() {
        let rig = Rig(text: longText)
        rig.refresh(reveal: SourceLineReveal(line: 100, token: 1))
        rig.textView.setSelectedRange(NSRange(location: 0, length: 0))
        rig.refresh(reveal: SourceLineReveal(line: 100, token: 1))
        XCTAssertEqual(rig.textView.selectedRange().location, 0, "same token: not asked again")
        rig.refresh(reveal: SourceLineReveal(line: 100, token: 2))
        XCTAssertGreaterThan(rig.textView.selectedRange().location, 0)
    }

    func testRevealBeyondTheEndLandsOnTheLastLine() {
        let rig = Rig(text: "one\ntwo\nthree")
        rig.refresh(reveal: SourceLineReveal(line: 99, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 8, length: 0))
    }

    func testRevealBeyondTheEndOfATextEndingInANewlineLandsOnItsLastLine() {
        let rig = Rig(text: "a\nb\n")
        rig.refresh(reveal: SourceLineReveal(line: 99, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 2, length: 0))
    }

    func testRevealInAnEmptyBufferDoesNotCrash() {
        let rig = Rig(text: "")
        rig.refresh(reveal: SourceLineReveal(line: 3, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 0, length: 0))
    }

    func testRevealOfTheFirstLine() {
        let rig = Rig(text: longText)
        rig.textView.setSelectedRange(NSRange(location: 50, length: 0))
        rig.refresh(reveal: SourceLineReveal(line: 0, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertEqual(rig.scrollView.contentView.bounds.origin.y, 0, accuracy: 0.5)
    }

    // MARK: Selecting a range

    func testASelectionRequestSelectsTheRangeAndScrollsToIt() {
        let rig = Rig(text: longText)
        let range = (longText as NSString).range(of: "line 150")
        rig.refresh(selection: TypstSelectionRequest(range: range.location..<NSMaxRange(range), token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), range)
        XCTAssertGreaterThan(rig.scrollView.contentView.bounds.origin.y, 100)
    }

    func testARangePastTheEndIsClamped() {
        let rig = Rig(text: "abcdef")
        rig.refresh(selection: TypstSelectionRequest(range: 4..<99, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 4, length: 2))
        rig.refresh(selection: TypstSelectionRequest(range: 50..<60, token: 2))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 6, length: 0))
    }

    func testAnEmptyRangePutsTheCursorThere() {
        let rig = Rig(text: "abcdef")
        rig.refresh(selection: TypstSelectionRequest(range: 3..<3, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 3, length: 0))
    }

    func testASelectionRequestIsNotRepeatedWithTheSameToken() {
        let rig = Rig(text: "abcdef")
        rig.refresh(selection: TypstSelectionRequest(range: 1..<3, token: 1))
        rig.textView.setSelectedRange(NSRange(location: 5, length: 0))
        rig.refresh(selection: TypstSelectionRequest(range: 1..<3, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 5, length: 0))
        rig.refresh(selection: TypstSelectionRequest(range: 1..<3, token: 2))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 1, length: 2))
    }

    func testARequestWithoutARangeChangesNothing() {
        let rig = Rig(text: "abcdef")
        rig.textView.setSelectedRange(NSRange(location: 2, length: 1))
        rig.refresh(selection: TypstSelectionRequest(range: nil, token: 1))
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 2, length: 1))
    }

    // MARK: Top inset

    func testTheFirstLineStartsBelowTheTopInsetNotUnderIt() {
        let rig = Rig(text: "first\nsecond\n")
        rig.controller.update(rig.scrollView, text: rig.buffer.text, fontSize: 14, topInset: 60,
                              appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
        rig.scrollView.layoutSubtreeIfNeeded()
        XCTAssertEqual(rig.scrollView.contentView.bounds.origin.y, -60, accuracy: 0.5,
                       "the view rests with its top at the top of the text, below the inset")
    }

    func testChangingTheInsetKeepsTheViewAtTheTop() {
        let rig = Rig(text: "first\nsecond\n")
        rig.controller.update(rig.scrollView, text: rig.buffer.text, fontSize: 14, topInset: 60,
                              appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
        rig.controller.update(rig.scrollView, text: rig.buffer.text, fontSize: 14, topInset: 90,
                              appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
        XCTAssertEqual(rig.scrollView.contentView.bounds.origin.y, -90, accuracy: 0.5)
    }

    // MARK: Remembering the cursor

    func testTheCursorOfTheBufferFollowsTheSelection() {
        let rig = Rig(text: "abcdef")
        XCTAssertEqual(rig.buffer.cursorOffset, 0)
        rig.textView.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertEqual(rig.buffer.cursorOffset, 4)
        rig.textView.setSelectedRange(NSRange(location: 2, length: 3))
        XCTAssertEqual(rig.buffer.cursorOffset, 2, "a selection counts from its start")
    }

    func testBuildingTheViewDoesNotForgetARestoredCursor() {
        let buffer = TypstBuffer(text: "abcdef", fidelity: .utf8LF)
        buffer.cursorOffset = 5
        let controller = TypstSourceEditorController(buffer: buffer)
        _ = controller.makeScrollView()
        XCTAssertEqual(buffer.cursorOffset, 5, "setting the text resets the selection but is not the cursor moving")
    }

    func testARestoredCursorIsSelectedAndKept() {
        let buffer = TypstBuffer(text: "abcdef", fidelity: .utf8LF)
        buffer.cursorOffset = 5
        let controller = TypstSourceEditorController(buffer: buffer)
        let scrollView = controller.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        controller.update(scrollView, text: buffer.text, fontSize: 14, topInset: 0, appearanceName: nil,
                          reveal: SourceLineReveal(line: 0, token: 0),
                          selection: TypstSelectionRequest(range: 5..<5, token: 1))
        XCTAssertEqual(controller.textView?.selectedRange(), NSRange(location: 5, length: 0))
        XCTAssertEqual(buffer.cursorOffset, 5)
    }

    // MARK: Pasting pictures (T6.1b)

    /// Puts `text` on the general pasteboard for `body`, and gives the reader's clipboard back after.
    private func withClipboard(_ text: String, _ body: () -> Void) {
        let saved = NSPasteboard.general.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        defer {
            NSPasteboard.general.clearContents()
            for item in saved ?? [] {
                let restored = NSPasteboardItem()
                for (type, data) in item { restored.setData(data, forType: type) }
                NSPasteboard.general.writeObjects([restored])
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        body()
    }

    func testAPasteThePictureHookTakesIsNotPastedAsText() {
        withClipboard("XY") {
            let rig = Rig(text: "abc")
            let view = rig.textView as! TypstSourceTextView
            var asked = 0
            view.pasteImage = { _ in asked += 1; return true }
            view.setSelectedRange(NSRange(location: 3, length: 0))
            view.paste(nil)
            XCTAssertEqual(asked, 1)
            XCTAssertEqual(view.string, "abc", "what the hook took is not pasted again as text")
        }
    }

    func testAPasteTheHookLeavesIsPastedAsText() {
        withClipboard("XY") {
            let rig = Rig(text: "abc")
            let view = rig.textView as! TypstSourceTextView
            var asked = 0
            view.pasteImage = { _ in asked += 1; return false }
            view.setSelectedRange(NSRange(location: 3, length: 0))
            view.paste(nil)
            XCTAssertEqual(asked, 1)
            XCTAssertEqual(view.string, "abcXY")
        }
    }

    func testPasteIsEnabledForAPictureOnlyWhenThereIsAHook() {
        let rig = Rig(text: "abc")
        let view = rig.textView as! TypstSourceTextView
        XCTAssertFalse(view.readablePasteboardTypes.contains(.png), "a plain text view reads only text")
        view.pasteImage = { _ in true }
        XCTAssertTrue(view.readablePasteboardTypes.contains(.png), "or Paste stays dimmed for a screenshot")
        XCTAssertTrue(view.readablePasteboardTypes.contains(.tiff))
        XCTAssertTrue(view.readablePasteboardTypes.count > 2, "and what it read before is still read: \(view.readablePasteboardTypes.map(\.rawValue))")
    }

    func testWithoutAHookAPasteIsAsUsual() {
        let rig = Rig(text: "abc")
        let view = rig.textView as! TypstSourceTextView
        XCTAssertNil(view.pasteImage)
    }

    func testTheEditorGivesItsHookToTheView() {
        let buffer = TypstBuffer(text: "", fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        controller.pasteImage = { _ in true }
        _ = controller.makeScrollView()
        XCTAssertNotNil((controller.textView as? TypstSourceTextView)?.pasteImage)
    }
}
