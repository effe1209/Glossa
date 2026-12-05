import AppKit
import XCTest
@testable import TypstEditor

/// T4b.6: the catalog's snippets in the completion popup.
final class TypstSnippetCompletionsRulesTests: XCTestCase {
    /// `|` marks the caret.
    private func items(_ fixture: String, explicit: Bool = false) -> (from: Int, labels: [String])? {
        let parts = fixture.components(separatedBy: "|")
        let text = parts[0] + parts[1]
        let caret = (parts[0] as NSString).length
        return TypstSnippetCompletions.items(in: text as NSString, caret: caret, explicit: explicit).map { ($0.from, $0.items.map(\.label)) }
    }

    func testAnExactTriggerAtTheStartOfALineOffersItsSnippet() {
        let found = items("tab|")
        XCTAssertEqual(found?.from, 0)
        XCTAssertEqual(found?.labels, ["Table"])
        XCTAssertEqual(items("some text\nfig|")?.labels, ["Figure"])
        XCTAssertEqual(items("  h2|")?.from, 2, "after the indentation")
        XCTAssertEqual(items("\timg|")?.labels, ["Image"])
        XCTAssertEqual(items("TAB|")?.labels, ["Table"], "case does not matter")
    }

    func testTypingOnlyAPrefixOffersNothing() {
        XCTAssertNil(items("ta|"))
        XCTAssertNil(items("f|"))
        XCTAssertNil(items("tabl|"))
    }

    func testAWordInTheMiddleOfALineIsJustAWord() {
        XCTAssertNil(items("the tab|"))
        XCTAssertNil(items("- tab|"))
        XCTAssertNil(items("#tab|"))
        XCTAssertNil(items("= link|"))
        XCTAssertNil(items("$ eq|"))
    }

    func testACaretInsideAWordDoesNotCompleteIt() {
        XCTAssertNil(items("ta|ble"))
        XCTAssertNil(items("tab|le"))
        XCTAssertEqual(items("tab| rest")?.labels, ["Table"], "a space after is fine")
    }

    func testAskingWithAKeyOffersEverySnippetWhoseTriggerBeginsWithTheWord() {
        XCTAssertEqual(items("e|", explicit: true)?.labels, ["Equation", "Equation block"])
        XCTAssertEqual(items("f|", explicit: true)?.labels, ["Footnote", "Figure"], "the shorter trigger first")
        XCTAssertNil(items("zzz|", explicit: true))
        XCTAssertNil(items("|", explicit: true), "no word, nothing")
        XCTAssertNil(items("the e|", explicit: true), "still only where a line begins")
    }

    func testTheSnippetItemDescribesItselfAndNamesItsTrigger() {
        let item = TypstSnippetCompletions.item(for: TypstSnippets.snippet(forTrigger: "fig")!)
        XCTAssertEqual(item.kind, "snippet")
        XCTAssertEqual(item.label, "Figure")
        XCTAssertEqual(item.snippetID, "figure")
        XCTAssertTrue(item.detail?.hasSuffix("Trigger: fig.") == true, item.detail ?? "")
        XCTAssertNil(item.apply)
    }

    func testTheSnippetsComeBeforeWhatTheCoreOffersAndOnlySharedRangesAreKept() {
        let core = TypstCompletionResult(from: 0, items: [TypstCompletionItem(kind: "func", label: "table", apply: "table(${})", detail: nil, symbol: nil)])
        let merged = TypstSnippetCompletions.merged(core: core, text: "tab", caret: 3, explicit: false)
        XCTAssertEqual(merged?.from, 0)
        XCTAssertEqual(merged?.items.map(\.label), ["Table", "table"])
        let elsewhere = TypstCompletionResult(from: 5, items: core.items)
        XCTAssertEqual(TypstSnippetCompletions.merged(core: elsewhere, text: "tab", caret: 3, explicit: false)?.items.map(\.label), ["Table"],
                       "the core's options replace other text: they cannot share the list")
    }

    func testWithoutSnippetsTheCoreAnswerIsUntouched() {
        let core = TypstCompletionResult(from: 1, items: [TypstCompletionItem(kind: "func", label: "heading", apply: nil, detail: nil, symbol: nil)])
        XCTAssertEqual(TypstSnippetCompletions.merged(core: core, text: "#hea", caret: 4, explicit: false), core)
        XCTAssertNil(TypstSnippetCompletions.merged(core: nil, text: "words", caret: 5, explicit: false))
    }

    func testTheCatalogFindsASnippetByItsId() {
        XCTAssertEqual(TypstSnippets.snippet(withID: "table")?.trigger, "tab")
        XCTAssertEqual(TypstSnippets.snippet(withID: "heading2")?.trigger, "h2")
        XCTAssertNil(TypstSnippets.snippet(withID: "nope"))
    }

    func testEveryTriggerOfTheCatalogOffersItself() {
        for snippet in TypstSnippets.all {
            let found = TypstSnippetCompletions.items(in: snippet.trigger as NSString, caret: (snippet.trigger as NSString).length, explicit: false)
            XCTAssertEqual(found?.items.first?.snippetID, snippet.id, snippet.trigger)
        }
    }

    func testOffsetsAreUTF16AfterEmoji() {
        let text = "😀\nfig"
        let found = TypstSnippetCompletions.items(in: text as NSString, caret: (text as NSString).length, explicit: false)
        XCTAssertEqual(found?.from, 3)
    }
}

/// In the real text view.
@MainActor
final class TypstSnippetCompletionsInViewTests: XCTestCase {
    @MainActor
    private struct Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let window: NSWindow
        var view: TypstSourceTextView { controller.textView as! TypstSourceTextView }
        init(text: String, caret: Int? = nil, core: TypstCompletionResult? = nil) {
            buffer = TypstBuffer(text: text, fidelity: .utf8LF)
            controller = TypstSourceEditorController(buffer: buffer)
            controller.completionProvider = { _, _, _ in core }
            let scrollView = controller.makeScrollView()
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = scrollView
            scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
            controller.highlighter.quickDelay = .seconds(100); controller.highlighter.fullDelay = .seconds(100)
            controller.update(scrollView, text: text, fontSize: 14, topInset: 0, appearanceName: nil, reveal: SourceLineReveal(line: 0, token: 0))
            window.makeFirstResponder(controller.textView)
            controller.textView!.setSelectedRange(NSRange(location: caret ?? (text as NSString).length, length: 0))
        }
        func type(_ s: String) { view.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        var text: String { view.string }
        func settle() async { try? await Task.sleep(for: .milliseconds(450)) }
    }

    func testTypingATriggerShowsItAndTabWritesTheSnippetInPlaceOfTheWord() async {
        let rig = Rig(text: "Intro\n")
        for c in ["t", "a", "b"] { rig.type(c) }
        await rig.settle()
        let model = rig.view.completion?.model
        XCTAssertEqual(model?.items.map(\.label), ["Table"])
        rig.view.insertTab(nil)
        XCTAssertTrue(rig.text.hasPrefix("Intro\n#figure(\n  table(\n    columns: 3,"), rig.text)
        XCTAssertFalse(rig.text.contains("\ntab"), "the word that asked for it is gone")
        XCTAssertFalse(rig.text.hasPrefix("Intro\n#figure(\n  table(\n    columns: 3,\ntab"))
        XCTAssertEqual((rig.text as NSString).substring(with: rig.view.selectedRange()), "Header 1", "its first placeholder is selected")
    }

    func testAcceptingIsOneUndoStepAndRestoresTheTypedWord() async {
        let rig = Rig(text: "")
        for c in ["f", "i", "g"] { rig.type(c) }
        await rig.settle()
        rig.view.insertNewline(nil)
        XCTAssertTrue(rig.text.hasPrefix("#figure("))
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.text, "fig")
    }

    func testABlockAfterIndentationKeepsIt() async {
        let rig = Rig(text: "  ")
        for c in ["h", "2"] { rig.type(c) }
        await rig.settle()
        rig.view.insertTab(nil)
        XCTAssertEqual(rig.text, "  #heading(level: 2, numbering: \"1.\")[Title]")
    }

    func testTheSnippetStandsBeforeTheCoreOptionsInTheList() async {
        let core = TypstCompletionResult(from: 0, items: [TypstCompletionItem(kind: "func", label: "table", apply: nil, detail: nil, symbol: nil)])
        let rig = Rig(text: "", core: core)
        for c in ["t", "a", "b"] { rig.type(c) }
        await rig.settle()
        XCTAssertEqual(rig.view.completion?.model?.items.map(\.label), ["Table", "table"])
    }

    func testPlainProseOpensNothing() async {
        let rig = Rig(text: "")
        for c in "We saw the tab key" { rig.type(String(c)) }
        await rig.settle()
        XCTAssertNil(rig.view.completion?.model, "no popup while writing a sentence")
        XCTAssertEqual(rig.text, "We saw the tab key")
    }

    func testAKeyAsksForTheSnippetsByPrefixAtOnce() async {
        let rig = Rig(text: "e")
        rig.view.complete(nil)
        await rig.settle()
        XCTAssertEqual(rig.view.completion?.model?.items.map(\.label), ["Equation", "Equation block"])
        rig.view.moveDown(nil)
        rig.view.insertTab(nil)
        XCTAssertEqual(rig.text, "$ x $")
    }

    func testEverySnippetOfTheCatalogIsWrittenByItsTrigger() async {
        for snippet in TypstSnippets.all {
            let rig = Rig(text: "")
            for c in snippet.trigger { rig.type(String(c)) }
            try? await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(rig.view.completion?.model?.items.first?.snippetID, snippet.id, snippet.trigger)
            rig.view.insertTab(nil)
            XCTAssertEqual(rig.text, snippet.expanded.text, "the snippet for `\(snippet.trigger)` is written as the catalog has it")
        }
    }

    func testEscapeClosesItAndTheWordStays() async {
        let rig = Rig(text: "")
        for c in ["t", "a", "b"] { rig.type(c) }
        await rig.settle()
        rig.view.cancelOperation(nil)
        XCTAssertEqual(rig.text, "tab")
        XCTAssertNil(rig.view.completion?.model)
    }
}
