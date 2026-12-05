import AppKit
import XCTest
@testable import TypstEditor

private func item(_ label: String, apply: String? = nil, kind: String = "func", detail: String? = nil) -> TypstCompletionItem {
    TypstCompletionItem(kind: kind, label: label, apply: apply, detail: detail, symbol: nil)
}

/// T4.10: the popup's logic, on plain values.
final class TypstCompletionModelTests: XCTestCase {
    private func model(_ labels: [String], from: Int = 0, keeping: String? = nil) -> TypstCompletionModel {
        TypstCompletionModel(TypstCompletionResult(from: from, items: labels.map { item($0) }), keeping: keeping)!
    }

    func testNothingToOfferMakesNoModel() {
        XCTAssertNil(TypstCompletionModel(TypstCompletionResult(from: 0, items: [])))
    }

    func testMovingWrapsAroundTheEnds() {
        var m = model(["a", "b", "c"])
        m.move(by: -1)
        XCTAssertEqual(m.selectedItem.label, "c")
        m.move(by: 1)
        XCTAssertEqual(m.selectedItem.label, "a")
        m.move(by: 1); m.move(by: 1); m.move(by: 1)
        XCTAssertEqual(m.selectedItem.label, "a")
    }

    func testTheVisibleRowsFollowTheChoice() {
        var m = model((0..<20).map { "i\($0)" })
        XCTAssertEqual(m.visibleRange, 0..<8)
        for _ in 0..<8 { m.move(by: 1) }
        XCTAssertEqual(m.selected, 8)
        XCTAssertEqual(m.visibleRange, 1..<9)
        m.move(by: -1)
        XCTAssertEqual(m.visibleRange, 1..<9, "no scrolling while the choice stays in view")
        m.move(by: -1)  // wraps from 0 to the last
        m.move(by: -1)
        m.move(by: 1)
        XCTAssertTrue(m.visibleRange.contains(m.selected))
    }

    func testFewerThanTheVisibleRowsShowsThemAll() {
        XCTAssertEqual(model(["a", "b"]).visibleRange, 0..<2)
    }

    func testTheChoiceIsKeptByLabelWhenTheListChanges() {
        XCTAssertEqual(model(["a", "b", "c"], keeping: "c").selectedItem.label, "c")
        XCTAssertEqual(model(["a", "b"], keeping: "gone").selectedItem.label, "a")
    }

    func testAcceptingReplacesTheTypedText() {
        let edit = TypstCompletionModel.edit(accepting: item("heading"), from: 1, caret: 4)
        XCTAssertEqual(edit.range, NSRange(location: 1, length: 3))
        XCTAssertEqual(edit.text, "heading")
        XCTAssertEqual(edit.selection, NSRange(location: 8, length: 0))
    }

    func testASnippetSelectsItsFirstPlaceholder() {
        let edit = TypstCompletionModel.edit(accepting: item("text", apply: "text(${body})"), from: 1, caret: 3)
        XCTAssertEqual(edit.text, "text(body)")
        XCTAssertEqual(edit.selection, NSRange(location: 6, length: 4))
        let empty = TypstCompletionModel.expand("f(${})")
        XCTAssertEqual(empty.text, "f()")
        XCTAssertEqual(empty.selection, NSRange(location: 2, length: 0))
        let two = TypstCompletionModel.expand("a(${x}, ${y})")
        XCTAssertEqual(two.text, "a(x, y)")
        XCTAssertEqual(two.selection, NSRange(location: 2, length: 1), "the first one")
        XCTAssertEqual(TypstCompletionModel.expand("broken ${open").text, "broken ${open")
    }

    func testSnippetOffsetsAreUTF16() {
        let r = TypstCompletionModel.expand("😀(${é})")
        XCTAssertEqual(r.text, "😀(é)")
        XCTAssertEqual(r.selection, NSRange(location: 3, length: 1))
    }

    func testWhichCharactersAsk() {
        func trigger(_ s: String) -> Bool { TypstCompletionModel.isTrigger(s as NSString, caret: (s as NSString).length) }
        for yes in ["#", "#he", "x.", "f(", "f(a,", "(a:", "$", "a_b", "a-b", "\"", "dir/"] { XCTAssertTrue(trigger(yes), yes) }
        for no in ["", "a ", "a\n", "a)"] { XCTAssertFalse(trigger(no), no) }
    }
}

/// In the real text view, with a provider that answers from a script.
@MainActor
final class TypstCompletionInViewTests: XCTestCase {
    @MainActor
    private final class Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let window: NSWindow
        var asked: [(text: String, caret: Int, explicit: Bool)] = []
        var answer: (String, Int, Bool) -> TypstCompletionResult?
        var delay: Duration = .zero
        var textView: TypstSourceTextView { controller.textView as! TypstSourceTextView }

        init(text: String, answer: @escaping (String, Int, Bool) -> TypstCompletionResult?) {
            self.answer = answer
            buffer = TypstBuffer(text: text, fidelity: .utf8LF)
            controller = TypstSourceEditorController(buffer: buffer)
            let holder = Box()
            controller.completionProvider = { text, caret, explicit in
                holder.rig?.asked.append((text, caret, explicit))
                if let d = holder.rig?.delay, d > .zero { try? await Task.sleep(for: d) }
                return holder.rig?.answer(text, caret, explicit)
            }
            let scrollView = controller.makeScrollView()
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = scrollView
            scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
            controller.highlighter.quickDelay = .seconds(100); controller.highlighter.fullDelay = .seconds(100)
            controller.update(scrollView, text: text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            holder.rig = self
        }
        final class Box { weak var rig: Rig? }

        func type(_ s: String) { textView.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        var text: String { textView.string }
        var coordinator: TypstCompletionCoordinator { textView.completion! }
    }

    /// Lets the debounce pass and the provider answer.
    private func settle() async { try? await Task.sleep(for: .milliseconds(400)) }

    private static func headings(_ text: String, _ caret: Int, _ explicit: Bool) -> TypstCompletionResult? {
        let ns = text as NSString
        var from = caret
        while from > 0, let u = Unicode.Scalar(ns.character(at: from - 1)), Character(u).isLetter { from -= 1 }
        let typed = ns.substring(with: NSRange(location: from, length: caret - from)).lowercased()
        let all = [item("heading", detail: "A section title."), item("highlight"), item("hide")]
        let items = all.filter { $0.label.hasPrefix(typed) }
        return items.isEmpty ? nil : TypstCompletionResult(from: from, items: items)
    }

    func testTypingShowsThePopupAndReturnAcceptsAsOneUndoStep() async {
        let rig = Rig(text: "#", answer: Self.headings)
        rig.type("h")
        XCTAssertFalse(rig.coordinator.isActive, "typing never waits for the provider")
        await settle()
        XCTAssertTrue(rig.coordinator.isActive)
        XCTAssertEqual(rig.coordinator.model?.items.count, 3)
        rig.textView.moveDown(nil)
        XCTAssertEqual(rig.coordinator.model?.selectedItem.label, "highlight")
        rig.textView.insertNewline(nil)
        XCTAssertEqual(rig.text, "#highlight")
        XCTAssertFalse(rig.coordinator.isActive)
        await settle()
        XCTAssertEqual(rig.asked.count, 1, "accepting does not ask again")
        XCTAssertFalse(rig.coordinator.isActive)
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.text, "#h", "accepting is one undo step")
    }

    func testTabAcceptsAndEscapeClosesWithoutChangingTheText() async {
        let rig = Rig(text: "#", answer: Self.headings)
        rig.type("h"); await settle()
        rig.textView.cancelOperation(nil)
        XCTAssertFalse(rig.coordinator.isActive)
        XCTAssertEqual(rig.text, "#h")
        rig.type("e"); await settle()
        XCTAssertTrue(rig.coordinator.isActive)
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.text, "#heading")
    }

    func testArrowsAndReturnAreOrdinaryWithoutAPopup() {
        let rig = Rig(text: "ab\ncd", answer: { _, _, _ in nil })
        rig.textView.setSelectedRange(NSRange(location: 1, length: 0))
        rig.textView.insertNewline(nil)
        XCTAssertEqual(rig.text, "a\nb\ncd")
    }

    func testOnlyTheNewestQuestionIsAnswered() async {
        let rig = Rig(text: "#", answer: Self.headings)
        rig.delay = .milliseconds(150)
        rig.type("h")
        try? await Task.sleep(for: .milliseconds(200))   // the first question is in flight
        rig.type("i")                                     // a newer one
        await settle(); await settle()
        XCTAssertEqual(rig.coordinator.model?.items.map(\.label), ["highlight", "hide"], "the answer for `#hi`, not for `#h`")
    }

    func testAnAnswerForTextThatChangedIsDropped() async {
        let rig = Rig(text: "#", answer: Self.headings)
        rig.delay = .milliseconds(250)
        rig.type("h")
        try? await Task.sleep(for: .milliseconds(250))
        rig.textView.setSelectedRange(NSRange(location: 0, length: 0))   // the caret moved while asking
        await settle(); await settle()
        XCTAssertFalse(rig.coordinator.isActive)
    }

    func testMovingTheCaretOrClickingClosesIt() async {
        let rig = Rig(text: "#", answer: Self.headings)
        rig.type("h"); await settle()
        XCTAssertTrue(rig.coordinator.isActive)
        rig.textView.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertFalse(rig.coordinator.isActive)
    }

    func testKeepingTypingNarrowsAndALostMatchClosesIt() async {
        let rig = Rig(text: "#", answer: Self.headings)
        rig.type("h"); await settle()
        rig.type("e"); await settle()
        XCTAssertEqual(rig.coordinator.model?.items.map(\.label), ["heading"])
        rig.type("z"); await settle()
        XCTAssertFalse(rig.coordinator.isActive)
    }

    func testAnExplicitRequestAsksAtOnceAndEvenAfterASpace() async {
        let rig = Rig(text: "#h ", answer: { text, caret, explicit in
            explicit ? TypstCompletionResult(from: caret, items: [item("hide")]) : nil
        })
        rig.textView.complete(nil)
        await settle()
        XCTAssertTrue(rig.coordinator.isActive)
        XCTAssertEqual(rig.asked.last?.explicit, true)
    }

    func testASnippetSelectionAfterAccepting() async {
        let rig = Rig(text: "#", answer: { _, caret, _ in
            TypstCompletionResult(from: 1, items: [item("text", apply: "text(${body})")])
        })
        rig.type("t"); await settle()
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.text, "#text(body)")
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 6, length: 4))
    }

    func testNoProviderMeansNoCoordinator() {
        let buffer = TypstBuffer(text: "#", fidelity: .utf8LF)
        let controller = TypstSourceEditorController(buffer: buffer)
        _ = controller.makeScrollView()
        XCTAssertNil((controller.textView as? TypstSourceTextView)?.completion)
    }
}
