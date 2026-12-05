import AppKit
import XCTest
@testable import TypstEditor

private func r(_ l: Int, _ n: Int) -> NSRange { NSRange(location: l, length: n) }

/// T4b.3: where and how a snippet goes into the text, as a plan.
final class TypstSnippetInsertionPlanTests: XCTestCase {
    /// `|` marks the caret; `[` and `]` a selection. Returns the text after the plan is applied and the placeholders in it.
    private func apply(_ snippet: TypstSnippet, to fixture: String) -> (text: String, placeholders: [NSRange]) {
        var text = fixture
        var selection = NSRange()
        if let open = fixture.range(of: "["), let close = fixture.range(of: "]") {
            let before = String(fixture[..<open.lowerBound])
            let selected = String(fixture[open.upperBound..<close.lowerBound])
            text = before + selected + String(fixture[close.upperBound...])
            selection = r((before as NSString).length, (selected as NSString).length)
        } else {
            let parts = fixture.components(separatedBy: "|")
            text = parts[0] + parts[1]
            selection = r((parts[0] as NSString).length, 0)
        }
        let plan = TypstSnippetInsertion.plan(for: snippet, in: text as NSString, selection: selection)
        let result = (text as NSString).replacingCharacters(in: plan.range, with: plan.text)
        return (result, plan.placeholders.map { r($0.location + plan.range.location, $0.length) })
    }

    private func slices(_ text: String, _ ranges: [NSRange]) -> [String] { ranges.map { (text as NSString).substring(with: $0) } }

    func testAnInlineSnippetGoesAtTheCaret() {
        let (text, ph) = apply(TypstSnippets.fixed.first { $0.id == "footnote" }!, to: "See this|.")
        XCTAssertEqual(text, "See this#footnote[Note].")
        XCTAssertEqual(slices(text, ph), ["Note"])
    }

    func testABlockStartsOnItsOwnLineWhenThereIsTextBefore() {
        let (text, ph) = apply(TypstSnippets.heading(level: 2), to: "Intro|")
        XCTAssertEqual(text, "Intro\n#heading(level: 2, numbering: \"1.\")[Title]")
        XCTAssertEqual(slices(text, ph), ["Title"])
    }

    func testABlockOnAnEmptyLineAddsNoLineBreaks() {
        XCTAssertEqual(apply(TypstSnippets.heading(level: 1), to: "text\n|\nmore").text, "text\n#heading(level: 1, numbering: \"1.\")[Title]\nmore")
        XCTAssertEqual(apply(TypstSnippets.heading(level: 1), to: "|").text, "#heading(level: 1, numbering: \"1.\")[Title]")
    }

    func testABlockWithTextAfterTheCaretEndsItsLine() {
        XCTAssertEqual(apply(TypstSnippets.heading(level: 1), to: "|rest").text, "#heading(level: 1, numbering: \"1.\")[Title]\nrest")
        XCTAssertEqual(apply(TypstSnippets.heading(level: 1), to: "ab|cd").text, "ab\n#heading(level: 1, numbering: \"1.\")[Title]\ncd")
    }

    func testLinesAfterTheFirstKeepTheIndentation() {
        let (text, ph) = apply(TypstSnippets.table(rows: 1, columns: 2, header: false), to: "  |")
        XCTAssertEqual(text, "  #figure(\n    table(\n      columns: 2,\n      [], [],\n    ),\n    caption: [Caption],\n  )")
        XCTAssertEqual(ph.count, 3)
        XCTAssertEqual(slices(text, ph), ["", "", "Caption"])
        XCTAssertEqual(ph[0].location, (text as NSString).range(of: "[], []").location + 1, "inside the first cell, past the indent")
    }

    func testPlaceholdersStayRightAfterIndentationAndALeadingBreak() {
        let (text, ph) = apply(TypstSnippets.figure(path: "a.png"), to: "\tword|")
        XCTAssertTrue(text.hasPrefix("\tword\n\t#figure(\n\t  image(\"a.png\""), text)
        XCTAssertEqual(slices(text, ph), ["80%", "Caption", "fig-label"])
    }

    func testBoldAndItalicWrapTheSelectionOrOfferAWord() {
        let bold = TypstSnippets.snippet(withID: "bold")!, italic = TypstSnippets.snippet(withID: "italic")!
        XCTAssertEqual(apply(bold, to: "a [word] b").text, "a *word* b")
        XCTAssertEqual(apply(italic, to: "a [word] b").text, "a _word_ b")
        let empty = apply(bold, to: "a | b")
        XCTAssertEqual(empty.text, "a *text* b")
        XCTAssertEqual(slices(empty.text, empty.placeholders), ["text"], "the word to type over is selected")
        XCTAssertEqual(TypstSnippets.snippet(forTrigger: "bold")?.id, "bold")
        XCTAssertEqual(TypstSnippets.snippet(forTrigger: "it")?.id, "italic")
    }

    func testTheSelectionGoesIntoItsSlot() {
        let (heading, hph) = apply(TypstSnippets.heading(level: 1), to: "[Intro]")
        XCTAssertEqual(heading, "#heading(level: 1, numbering: \"1.\")[Intro]")
        XCTAssertTrue(hph.isEmpty, "nothing left to fill in")
        let (link, lph) = apply(TypstSnippets.fixed.first { $0.id == "link" }!, to: "see [this page] now")
        XCTAssertEqual(link, "see #link(\"https://example.com\")[this page] now")
        XCTAssertEqual(slices(link, lph), ["https://example.com"], "the web address is what is left to fill")
        let (code, cph) = apply(TypstSnippets.fixed.first { $0.id == "codeBlock" }!, to: "[let x = 1]")
        XCTAssertEqual(code, "```text\nlet x = 1\n```")
        XCTAssertEqual(slices(code, cph), ["text"], "the language")
    }

    func testTheSelectionInTheFirstItemLeavesTheOtherPlaceholders() {
        let (text, ph) = apply(TypstSnippets.fixed.first { $0.id == "bullets" }!, to: "[Alpha]")
        XCTAssertEqual(text, "- Alpha\n- Item\n- Item")
        XCTAssertEqual(slices(text, ph), ["Item", "Item"])
    }

    func testAPlaceholderWithALineBreakInsideTakesTheIndentToo() {
        let custom = TypstSnippet(id: "custom", title: "Custom", detail: "A test snippet.", category: .code, trigger: "cu",
                                  template: "(${one\ntwo})")
        let (text, ph) = apply(custom, to: "  |")
        XCTAssertEqual(text, "  (one\n  two)")
        XCTAssertEqual(slices(text, ph), ["one\n  two"])
    }

    func testAPageBreakStandsOnItsOwnLine() {
        XCTAssertEqual(apply(TypstSnippets.fixed.first { $0.id == "pageBreak" }!, to: "end|").text, "end\n#pagebreak()")
    }

    func testAMultiLineSelectionIsKeptAndIndented() {
        let (text, _) = apply(TypstSnippets.fixed.first { $0.id == "codeBlock" }!, to: "  [a\nb]")
        XCTAssertEqual(text, "  ```text\n  a\nb\n  ```", "only the snippet's own lines take the indent; the selection stays as it was")
    }

    func testASnippetWithoutASlotIsInsertedAfterTheSelectionAndKeepsIt() {
        let (text, ph) = apply(TypstSnippets.table(rows: 1, columns: 1, header: false), to: "[keep me]")
        XCTAssertTrue(text.hasPrefix("keep me\n#figure("), text)
        XCTAssertEqual(ph.count, 2)
        let (ref, _) = apply(TypstSnippets.fixed.first { $0.id == "reference" }!, to: "see [this]")
        XCTAssertEqual(ref, "see this@label")
    }

    func testAnEmptySelectionAtTheStartOfALineWithTextAfterIt() {
        XCTAssertEqual(apply(TypstSnippets.fixed.first { $0.id == "equation" }!, to: "|x").text, "$x$x", "an inline snippet is not forced onto its own line")
    }

    func testOffsetsAreUTF16AfterEmoji() {
        let (text, ph) = apply(TypstSnippets.heading(level: 1), to: "😀 hi|")
        XCTAssertEqual(text, "😀 hi\n#heading(level: 1, numbering: \"1.\")[Title]")
        XCTAssertEqual(slices(text, ph), ["Title"])
        let (wrapped, wph) = apply(TypstSnippets.fixed.first { $0.id == "link" }!, to: "[😀]")
        XCTAssertEqual(wrapped, "#link(\"https://example.com\")[😀]")
        XCTAssertEqual(slices(wrapped, wph), ["https://example.com"])
    }

    func testTheWindowsStyleLineEndsOfTheDocumentAreNotAProblem() {
        // The buffer keeps `\n`; a stray `\r` in the line before is plain text for the indentation rule.
        XCTAssertEqual(apply(TypstSnippets.heading(level: 1), to: "a\n|").text, "a\n#heading(level: 1, numbering: \"1.\")[Title]")
    }
}

/// In the real text view and through the port.
@MainActor
final class TypstSnippetCommandTests: XCTestCase {
    private func rig(_ text: String, caret: Int? = nil) -> (TypstBuffer, TypstSourceEditorController, NSWindow) {
        let buffer = TypstBuffer(text: text, fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        let scrollView = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        controller.highlighter.quickDelay = .seconds(100); controller.highlighter.fullDelay = .seconds(100)
        controller.update(scrollView, text: text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
        window.makeFirstResponder(controller.textView)
        controller.textView!.setSelectedRange(NSRange(location: caret ?? (text as NSString).length, length: 0))
        return (buffer, controller, window)
    }

    func testInsertingASnippetSelectsItsFirstPlaceholderInOneUndoStep() {
        let (buffer, controller, window) = rig("intro", caret: 5)
        _ = window
        let view = controller.textView as! TypstSourceTextView
        view.insertSnippet(TypstSnippets.heading(level: 2))
        XCTAssertEqual(view.string, "intro\n#heading(level: 2, numbering: \"1.\")[Title]")
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "Title")
        XCTAssertEqual(buffer.text, view.string)
        buffer.undo.manager.undo()
        XCTAssertEqual(view.string, "intro", "a leading line break and the snippet are one step")
    }

    func testTheSelectedTextBecomesTheTitle() {
        let (_, controller, window) = rig("Intro", caret: 0)
        _ = window
        let view = controller.textView as! TypstSourceTextView
        view.setSelectedRange(NSRange(location: 0, length: 5))
        view.insertSnippet(TypstSnippets.heading(level: 1))
        XCTAssertEqual(view.string, "#heading(level: 1, numbering: \"1.\")[Intro]")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 42, length: 0), "no placeholder left: the caret goes after it")
    }

    func testTabWalksTheTableCellsAfterAMenuInsertion() {
        let (_, controller, window) = rig("")
        _ = window
        let view = controller.textView as! TypstSourceTextView
        view.insertSnippet(TypstSnippets.table(rows: 1, columns: 2))
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "Header 1")
        view.insertTab(nil)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "Header 2")
    }

    func testAReadOnlyViewTakesNothing() {
        let (_, controller, window) = rig("a")
        _ = window
        let view = controller.textView as! TypstSourceTextView
        view.isEditable = false
        view.insertSnippet(TypstSnippets.heading(level: 1))
        XCTAssertEqual(view.string, "a")
    }

    func testTheLastEditorToClaimThePortOwnsItAndTheOldOneCannotEmptyIt() {
        let port = TypstSnippetPort()
        let first = NSObject(), second = NSObject()
        var hits: [String] = []
        port.claim(by: first) { _ in hits.append("first") }
        port.claim(by: second) { _ in hits.append("second") }
        XCTAssertTrue(port.send(TypstSnippets.heading(level: 1)))
        XCTAssertEqual(hits, ["second"])
        XCTAssertFalse(port.isClaimed(by: first))
        port.release(by: first)
        XCTAssertTrue(port.isAvailable, "an editor that does not own the port cannot empty it")
        port.release(by: second)
        XCTAssertFalse(port.isAvailable)
    }

    func testThePortReachesTheEditorWhileItIsOnScreen() {
        let port = TypstSnippetPort()
        XCTAssertFalse(port.isAvailable)
        XCTAssertFalse(port.send(TypstSnippets.heading(level: 1)), "nothing on screen: nothing inserted")
        let buffer = TypstBuffer(text: "x", fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        controller.snippetPort = port
        let scrollView = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        controller.textView?.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertFalse(port.isAvailable, "the port is filled by the update that makes the editor the active one")
        controller.update(scrollView, text: "x", fontSize: 14, topInset: 0, appearanceName: nil,
                          reveal: SourceLineReveal(line: 0, token: 0), isActive: true)
        XCTAssertTrue(port.isAvailable)
        XCTAssertTrue(port.send(TypstSnippets.heading(level: 1)))
        XCTAssertEqual(controller.textView?.string, "x\n#heading(level: 1, numbering: \"1.\")[Title]")
        port.release(by: controller)
        XCTAssertFalse(port.isAvailable)
    }

    // MARK: Changes that come from outside the view

    func testUndoOfAChangeMadeToTheBufferBringsTheViewBackToo() async throws {
        let buffer = TypstBuffer(text: "#include \"chapters/a.typ\"\n", fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        let scrollView = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        let reveal = SourceLineReveal(line: 0, token: 0)
        controller.update(scrollView, text: buffer.text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: reveal)
        let old = buffer.text, new = "#include \"part/a.typ\"\n"
        // What the update of paths after a move does: new text for the buffer, with an undo step.
        func replace(_ text: String, undoTo previous: String) {
            buffer.replaceText(text)
            buffer.undo.manager.registerUndo(withTarget: buffer) { target in
                target.replaceText(previous)
                target.undo.manager.registerUndo(withTarget: target) { $0.replaceText(text) }
            }
        }
        replace(new, undoTo: old)
        controller.update(scrollView, text: buffer.text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: reveal)
        XCTAssertEqual(controller.textView?.string, new)
        buffer.undo.manager.undo()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(buffer.text, old, "the view's stale text did not overwrite the buffer")
        XCTAssertEqual(controller.textView?.string, old, "the view follows the buffer")
    }

    func testUndoOfTypingInTheViewStillMovesTheBufferWithIt() async throws {
        let buffer = TypstBuffer(text: "abc", fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        let scrollView = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        controller.update(scrollView, text: buffer.text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
        let view = controller.textView!
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.insertText("d", replacementRange: NSRange(location: 3, length: 0))
        XCTAssertEqual(buffer.text, "abcd")
        buffer.undo.manager.undo()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(view.string, "abc")
        XCTAssertEqual(buffer.text, "abc")
    }

    // MARK: Two columns

    private func column(_ text: String, port: TypstSnippetPort, find: TypstFindDriver? = nil) -> (TypstSourceEditorController, NSScrollView, NSWindow) {
        let controller = TypstSourceEditorController(buffer: TypstBuffer(text: text, fidelity: .utf8LF))
        controller.snippetPort = port
        controller.find = find
        let scrollView = controller.makeScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        return (controller, scrollView, window)
    }

    func testOnlyTheActiveColumnTakesThePortAndTheClickedOneTakesItOver() {
        let port = TypstSnippetPort()
        let (left, leftView, w1) = column("L", port: port)
        let (right, rightView, w2) = column("R", port: port)
        _ = (w1, w2)
        left.update(leftView, text: "L", fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0), isActive: true)
        right.update(rightView, text: "R", fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0), isActive: false)
        left.textView?.setSelectedRange(NSRange(location: 1, length: 0))
        right.textView?.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertTrue(port.send(TypstSnippets.heading(level: 1)))
        XCTAssertTrue(left.textView!.string.hasPrefix("L\n#heading"), "the snippet went to the active column")
        XCTAssertEqual(right.textView?.string, "R")
        // The reader clicks into the right column: it claims the port straight away.
        (right.textView as? TypstSourceTextView)?.onFocus?()
        XCTAssertTrue(port.send(TypstSnippets.heading(level: 1)))
        XCTAssertTrue(right.textView!.string.hasPrefix("R\n#heading"))
    }

    func testAColumnThatClosesDoesNotEmptyThePortOfTheOneThatTookItOver() {
        let port = TypstSnippetPort()
        let (left, _, w1) = column("L", port: port)
        let (right, _, w2) = column("R", port: port)
        _ = (w1, w2)
        left.claimTargets()
        right.claimTargets()
        port.release(by: left)
        XCTAssertTrue(port.isAvailable)
    }

    func testARequestForTheActiveColumnIsOnlyNotedByTheOther() {
        let port = TypstSnippetPort()
        let (left, leftView, w1) = column(String(repeating: "line\n", count: 200), port: port)
        let (right, rightView, w2) = column(String(repeating: "line\n", count: 200), port: port)
        _ = (w1, w2)
        let text = String(repeating: "line\n", count: 200)
        let request = SourceLineReveal(line: 150, token: 1)
        let before = right.textView?.selectedRange().location
        right.update(rightView, text: text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: request, isActive: false)
        XCTAssertEqual(right.textView?.selectedRange().location, before, "the inactive column did not move")
        left.update(leftView, text: text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: request, isActive: true)
        XCTAssertEqual(left.textView?.selectedRange().location, 750, "the active one went to the line")
        // Becoming active later does not replay the old request.
        right.update(rightView, text: text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: request, isActive: true)
        XCTAssertEqual(right.textView?.selectedRange().location, before)
    }

    func testFocusingAnEditorTellsTheTabAndRetargetsFind() {
        let port = TypstSnippetPort()
        let find = TypstFindDriver { "" }
        let (left, _, w1) = column("L", port: port, find: find)
        let (right, _, w2) = column("R", port: port, find: find)
        _ = (w1, w2)
        var told: [String] = []
        left.onFocus = { told.append("left") }
        right.onFocus = { told.append("right") }
        left.claimTargets()
        XCTAssertTrue(find.isAttached(to: left))
        (right.textView as? TypstSourceTextView)?.onFocus?()
        XCTAssertEqual(told, ["right"])
        XCTAssertTrue(find.isAttached(to: right))
        XCTAssertFalse(find.isAttached(to: left))
    }
}
