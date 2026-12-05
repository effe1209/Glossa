import AppKit
import XCTest
@testable import TypstEditor

private func r(_ l: Int, _ n: Int) -> NSRange { NSRange(location: l, length: n) }

/// T4b.2: how placeholders follow the text, on plain values.
final class TypstSnippetSessionRulesTests: XCTestCase {
    /// `[a]` `[b]` `[c]` inside "#f([a], [b], [c])" starting at 0: placeholders at 4, 9, 14 (length 1), span 0..17.
    private func session(current: Int = 0) -> TypstSnippetSession {
        TypstSnippetSession(span: r(0, 17), placeholders: [r(4, 1), r(9, 1), r(14, 1)], current: current)!
    }

    func testNoPlaceholdersNoSession() {
        XCTAssertNil(TypstSnippetSession(span: r(0, 5), placeholders: []))
    }

    func testWalkingForwardThenFinishingAtTheEnd() {
        var s = session()
        XCTAssertEqual(s.current, r(4, 1))
        XCTAssertEqual(s.next(), .select(r(9, 1)))
        XCTAssertEqual(s.next(), .select(r(14, 1)))
        XCTAssertEqual(s.next(), .finish(r(17, 0)))
    }

    func testWalkingBackStopsAtTheFirst() {
        var s = session(current: 2)
        XCTAssertEqual(s.previous(), r(9, 1))
        XCTAssertEqual(s.previous(), r(4, 1))
        XCTAssertEqual(s.previous(), r(4, 1))
    }

    func testReplacingTheSelectedPlaceholderMovesTheOthers() {
        var s = session()
        XCTAssertTrue(s.noteEdit(range: r(4, 1), replacementLength: 5))   // "a" → "hello"
        XCTAssertEqual(s.placeholders, [r(4, 5), r(13, 1), r(18, 1)])
        XCTAssertEqual(s.span, r(0, 21))
        XCTAssertEqual(s.next(), .select(r(13, 1)))
    }

    func testTypingInsideAndAtTheEdgesOfTheCurrentPlaceholderGrowsIt() {
        var s = session()
        XCTAssertTrue(s.noteEdit(range: r(5, 0), replacementLength: 2))   // at its end
        XCTAssertEqual(s.current, r(4, 3))
        XCTAssertTrue(s.noteEdit(range: r(4, 0), replacementLength: 1))   // at its start
        XCTAssertEqual(s.current, r(4, 4))
        XCTAssertEqual(s.placeholders[1], r(12, 1))
    }

    func testTypingInAnEmptyPlaceholderFillsIt() {
        var s = TypstSnippetSession(span: r(0, 6), placeholders: [r(2, 0), r(4, 0)])!
        XCTAssertTrue(s.noteEdit(range: r(2, 0), replacementLength: 3))
        XCTAssertEqual(s.placeholders, [r(2, 3), r(7, 0)])
        XCTAssertEqual(s.span, r(0, 9))
    }

    func testAnInsertionAtAnotherPlaceholdersEdgeDoesNotJoinIt() {
        var s = session()
        XCTAssertTrue(s.noteEdit(range: r(9, 0), replacementLength: 2))   // at the start of the 2nd, while on the 1st
        XCTAssertEqual(s.placeholders, [r(4, 1), r(11, 1), r(16, 1)])
        var t = session()
        XCTAssertTrue(t.noteEdit(range: r(10, 0), replacementLength: 2))  // at its end
        XCTAssertEqual(t.placeholders, [r(4, 1), r(9, 1), r(16, 1)])
    }

    func testEditsBeforeAndAfterTheSnippet() {
        var s = session()
        XCTAssertTrue(s.noteEdit(range: r(0, 0), replacementLength: 3))
        XCTAssertEqual(s.span, r(3, 17))
        XCTAssertEqual(s.current, r(7, 1))
        XCTAssertTrue(s.noteEdit(range: r(30, 2), replacementLength: 0))
        XCTAssertEqual(s.span, r(3, 17))
    }

    func testDeletingTextInsideAPlaceholderShrinksIt() {
        var s = TypstSnippetSession(span: r(0, 12), placeholders: [r(2, 6)])!
        XCTAssertTrue(s.noteEdit(range: r(3, 2), replacementLength: 0))
        XCTAssertEqual(s.current, r(2, 4))
        XCTAssertEqual(s.span, r(0, 10))
    }

    func testAnEditCuttingAcrossAnEdgeEndsTheSession() {
        var s = session()
        XCTAssertFalse(s.noteEdit(range: r(3, 3), replacementLength: 0), "from before the placeholder into it")
        var t = session()
        XCTAssertFalse(t.noteEdit(range: r(4, 7), replacementLength: 1), "across two placeholders")
        var u = session()
        XCTAssertFalse(u.noteEdit(range: r(15, 5), replacementLength: 0), "out of the end of the snippet")
    }

    func testAReplacementTouchingAPlaceholderFromOutsideDoesNotCutIt() {
        var before = session()
        XCTAssertTrue(before.noteEdit(range: r(2, 2), replacementLength: 0), "ends exactly where the placeholder starts")
        XCTAssertEqual(before.placeholders[0], r(2, 1))
        var after = session()
        XCTAssertTrue(after.noteEdit(range: r(5, 3), replacementLength: 1), "starts exactly where the placeholder ends")
        XCTAssertEqual(after.placeholders, [r(4, 1), r(7, 1), r(12, 1)])
    }

    func testTypingAtTheEndOfAPlaceholderThatEndsTheSnippetGrowsTheSnippetToo() {
        var s = TypstSnippetSession(span: r(0, 8), placeholders: [r(3, 5)])!
        XCTAssertTrue(s.noteEdit(range: r(8, 0), replacementLength: 1))
        XCTAssertEqual(s.placeholders, [r(3, 6)])
        XCTAssertEqual(s.span, r(0, 9), "the snippet's end follows, so the caret still finishes after it")
        XCTAssertTrue(s.allows(selection: r(9, 0)))
    }

    func testAClickInsideALongPlaceholderMakesItCurrent() {
        var s = TypstSnippetSession(span: r(0, 12), placeholders: [r(2, 6), r(9, 2)], current: 1)!
        s.follow(selection: r(4, 0))
        XCTAssertEqual(s.index, 0)
        s.follow(selection: r(3, 2))
        XCTAssertEqual(s.index, 0)
    }

    func testAnEmptyPlaceholderNextToAnotherIsFoundExactly() {
        var s = TypstSnippetSession(span: r(0, 1), placeholders: [r(0, 1), r(1, 0)])!
        s.follow(selection: r(1, 0))
        XCTAssertEqual(s.index, 1)
    }

    func testTheSelectionMayStayInsideTheSnippetOnly() {
        let s = session()
        XCTAssertTrue(s.allows(selection: r(0, 0)))
        XCTAssertTrue(s.allows(selection: r(17, 0)))
        XCTAssertTrue(s.allows(selection: r(2, 5)))
        XCTAssertFalse(s.allows(selection: r(18, 0)))
        XCTAssertFalse(s.allows(selection: r(10, 9)))
    }

    func testClickingIntoAPlaceholderMakesItTheCurrentOne() {
        var s = session()
        s.follow(selection: r(14, 1))
        XCTAssertEqual(s.index, 2)
        s.follow(selection: r(6, 0))   // between placeholders: stays
        XCTAssertEqual(s.index, 2)
    }
}

/// In the real text view.
@MainActor
final class TypstSnippetInViewTests: XCTestCase {
    @MainActor
    private struct Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let window: NSWindow
        var textView: TypstSourceTextView { controller.textView as! TypstSourceTextView }
        init(text: String = "", caret: Int? = nil) {
            buffer = TypstBuffer(text: text, fidelity: .utf8LF)
            controller = TypstSourceEditorController(buffer: buffer)
            let scrollView = controller.makeScrollView()
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = scrollView
            scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
            controller.highlighter.quickDelay = .seconds(100); controller.highlighter.fullDelay = .seconds(100)
            controller.update(scrollView, text: text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: caret ?? (text as NSString).length, length: 0))
        }
        var text: String { textView.string }
        var selection: NSRange { textView.selectedRange() }
        func type(_ s: String) { textView.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        func insert(_ snippet: TypstSnippet, replacing range: NSRange? = nil) {
            let e = snippet.expanded
            textView.insertSnippet(text: e.text, placeholders: e.placeholders, replacing: range ?? selection)
        }
        func selected() -> String { (text as NSString).substring(with: selection) }
    }

    func testInsertingSelectsTheFirstPlaceholderAndTabWalksOnToTheEnd() {
        let rig = Rig(text: "before\n", caret: 7)
        rig.insert(TypstSnippets.table(rows: 1, columns: 2))
        XCTAssertEqual(rig.selected(), "Header 1")
        rig.textView.insertTab(nil); XCTAssertEqual(rig.selected(), "Header 2")
        rig.textView.insertTab(nil); XCTAssertEqual(rig.selection.length, 0, "an empty cell is a place for the caret")
        rig.textView.insertTab(nil); XCTAssertEqual(rig.selection.length, 0)
        rig.textView.insertTab(nil); XCTAssertEqual(rig.selected(), "Caption")
        let end = (rig.text as NSString).length
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.selection, NSRange(location: end, length: 0), "past the last placeholder the caret goes to the end")
        XCTAssertNil(rig.textView.snippetSession)
    }

    func testBacktabGoesBackAndStopsAtTheFirst() {
        let rig = Rig()
        rig.insert(TypstSnippets.table(rows: 1, columns: 2))
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.selected(), "Header 2")
        rig.textView.insertBacktab(nil); XCTAssertEqual(rig.selected(), "Header 1")
        rig.textView.insertBacktab(nil); XCTAssertEqual(rig.selected(), "Header 1")
    }

    func testTypingOverAPlaceholderReplacesItAndTheNextOneIsStillFound() {
        let rig = Rig()
        rig.insert(TypstSnippets.table(rows: 1, columns: 2))
        rig.type("Name of the thing")
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.selected(), "Header 2", "the later placeholder moved with the text")
        rig.type("Qty")
        XCTAssertTrue(rig.text.contains("[Name of the thing], [Qty]"))
        XCTAssertEqual(rig.buffer.text, rig.text)
    }

    func testABracketTypedOverASelectedPlaceholderReplacesItInsteadOfWrapping() {
        let rig = Rig()
        rig.insert(TypstSnippets.heading(level: 1))
        XCTAssertEqual(rig.selected(), "Title")
        rig.type("(")
        XCTAssertEqual(rig.text, "#heading(level: 1, numbering: \"1.\")[(]", "not the title kept inside brackets")
    }

    func testTheInsertionIsOneUndoStepAndEndsTheWalk() {
        let rig = Rig(text: "x", caret: 1)
        rig.insert(TypstSnippets.heading(level: 2))
        XCTAssertEqual(rig.text, "x#heading(level: 2, numbering: \"1.\")[Title]")
        XCTAssertNotNil(rig.textView.snippetSession)
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.text, "x")
        XCTAssertNil(rig.textView.snippetSession, "undo ends the session")
    }

    func testEscapeEndsTheWalkButKeepsTheText() {
        let rig = Rig()
        rig.insert(TypstSnippets.table(rows: 1, columns: 2))
        rig.textView.cancelOperation(nil)
        XCTAssertNil(rig.textView.snippetSession)
        let before = rig.selection
        rig.textView.insertTab(nil)
        XCTAssertNotEqual(rig.selection, before, "Tab is an ordinary tab again")
        XCTAssertTrue(rig.text.contains("\t") || rig.text.contains("  "))
    }

    func testMovingTheCaretOutOfTheSnippetEndsTheWalk() {
        let rig = Rig(text: "ab\n", caret: 3)
        rig.insert(TypstSnippets.heading(level: 1))
        XCTAssertNotNil(rig.textView.snippetSession)
        rig.textView.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertNil(rig.textView.snippetSession)
    }

    func testClickingIntoALaterPlaceholderContinuesFromThere() {
        let rig = Rig()
        rig.insert(TypstSnippets.table(rows: 1, columns: 3))
        let ns = rig.text as NSString
        rig.textView.setSelectedRange(ns.range(of: "Header 3"))
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.selection.length, 0, "the next placeholder after the third header is the first empty cell")
        XCTAssertNotNil(rig.textView.snippetSession)
    }

    func testAnEditElsewhereInTheSnippetKeepsTheWalk() {
        let rig = Rig()
        rig.insert(TypstSnippets.table(rows: 1, columns: 2))
        let ns = rig.text as NSString
        // Add text to the first line of the snippet, outside the placeholders.
        let columns = ns.range(of: "columns: 2")
        rig.textView.setSelectedRange(NSRange(location: NSMaxRange(columns), length: 0))
        rig.type("0")
        XCTAssertNotNil(rig.textView.snippetSession)
        rig.textView.setSelectedRange((rig.text as NSString).range(of: "Header 2"))
        rig.type("Z")
        XCTAssertTrue(rig.text.contains("[Header 1], [Z]"))
    }

    func testAnEmptyPlaceholderRightAfterAnotherIsReachedAndLeft() {
        let rig = Rig(text: "", caret: 0)
        rig.textView.insertSnippet(text: "a", placeholders: [NSRange(location: 0, length: 1), NSRange(location: 1, length: 0)], replacing: NSRange(location: 0, length: 0))
        XCTAssertEqual(rig.selected(), "a")
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.selection, NSRange(location: 1, length: 0))
        rig.textView.insertTab(nil)
        XCTAssertNil(rig.textView.snippetSession, "the second Tab finishes instead of landing on the same place again")
    }

    func testASnippetWithoutPlaceholdersLeavesTheCaretAfterIt() {
        let rig = Rig(text: "a ", caret: 2)
        rig.insert(TypstSnippets.fixed.first { $0.id == "pageBreak" }!)
        XCTAssertEqual(rig.text, "a #pagebreak()")
        XCTAssertEqual(rig.selection, NSRange(location: 14, length: 0))
        XCTAssertNil(rig.textView.snippetSession)
    }

    func testOffsetsAreUTF16AfterEmoji() {
        let rig = Rig(text: "😀 ", caret: 3)
        rig.insert(TypstSnippets.heading(level: 1))
        XCTAssertEqual(rig.selected(), "Title")
        rig.type("é")
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.selection, NSRange(location: (rig.text as NSString).length, length: 0))
    }

    func testAcceptingACompletionWithSeveralPlaceholdersLetsTabWalkThem() async {
        let buffer = TypstBuffer(text: "#", fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        controller.completionProvider = { _, _, _ in
            TypstCompletionResult(from: 1, items: [TypstCompletionItem(kind: "func", label: "grid", apply: "grid(columns: ${2}, ${body})", detail: nil, symbol: nil)])
        }
        let scrollView = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        controller.update(scrollView, text: "#", fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
        let view = controller.textView as! TypstSourceTextView
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.insertText("g", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(for: .milliseconds(400))
        view.insertTab(nil)
        XCTAssertEqual(view.string, "#grid(columns: 2, body)")
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "2")
        view.insertTab(nil)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "body")
        _ = window
    }
}
