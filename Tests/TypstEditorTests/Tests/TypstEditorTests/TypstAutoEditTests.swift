import AppKit
import XCTest
@testable import TypstEditor

/// The rules, on plain strings.
final class TypstAutoEditRulesTests: XCTestCase {
    private func apply(_ edit: TypstAutoEdit.Edit?, to text: String) -> (text: String, selection: NSRange)? {
        guard let edit else { return nil }
        return ((text as NSString).replacingCharacters(in: edit.range, with: edit.text), edit.selection)
    }

    /// `|` marks the caret in `fixture`.
    private func caret(_ fixture: String) -> (String, NSRange) {
        let parts = fixture.components(separatedBy: "|")
        precondition(parts.count == 2)
        return (parts[0] + parts[1], NSRange(location: (parts[0] as NSString).length, length: 0))
    }

    private func newline(_ fixture: String) -> String {
        let (text, selection) = caret(fixture)
        let result = apply(TypstAutoEdit.newline(in: text as NSString, selection: selection), to: text)!
        let ns = result.text as NSString
        return ns.replacingCharacters(in: NSRange(location: result.selection.location, length: 0), with: "|")
    }

    // MARK: Return

    func testReturnKeepsTheIndentation() {
        XCTAssertEqual(newline("  foo|"), "  foo\n  |")
        XCTAssertEqual(newline("\t\tfoo|"), "\t\tfoo\n\t\t|")
        XCTAssertEqual(newline("foo|"), "foo\n|")
        XCTAssertEqual(newline("|"), "\n|")
    }

    func testReturnInTheMiddleOfALineCarriesTheRestAlongAtTheSameIndent() {
        XCTAssertEqual(newline("  foo| bar"), "  foo\n  | bar")
    }

    func testAnOpenedBlockIndentsOneLevelMore() {
        XCTAssertEqual(newline("#let f(x) = {|"), "#let f(x) = {\n  |")
        XCTAssertEqual(newline("  items: (|"), "  items: (\n    |")
        XCTAssertEqual(newline("[|"), "[\n  |")
        XCTAssertEqual(newline("\tbody {|"), "\tbody {\n\t\t|", "a tab-indented line indents with a tab")
        XCTAssertEqual(newline("{   |"), "{   \n  |", "trailing spaces after the opener do not hide it")
    }

    func testABracketPairTheCaretIsInOpensOntoItsOwnLine() {
        XCTAssertEqual(newline("  f({|})"), "  f({\n    |\n  })")
        XCTAssertEqual(newline("[|]"), "[\n  |\n]")
        XCTAssertEqual(newline("\t(|)"), "\t(\n\t\t|\n\t)")
    }

    func testOnlyAMatchingPairSplits() {
        XCTAssertEqual(newline("{|]"), "{\n  |]")
        XCTAssertEqual(newline("(|x)"), "(\n  |x)")
    }

    func testReturnWithASelectionReplacesIt() {
        let result = apply(TypstAutoEdit.newline(in: "ab cd" as NSString, selection: NSRange(location: 1, length: 3)), to: "ab cd")!
        XCTAssertEqual(result.text, "a\nd")
        XCTAssertEqual(result.selection, NSRange(location: 2, length: 0))
    }

    func testACaretInsideTheIndentationTakesOnlyWhatIsBeforeIt() {
        XCTAssertEqual(newline("  | foo"), "  \n  | foo")
    }

    func testReturnAfterEmojiIsMeasuredInUTF16() {
        let (text, selection) = caret("😀 {|}")
        let edit = TypstAutoEdit.newline(in: text as NSString, selection: selection)
        XCTAssertEqual(edit.selection.location, selection.location + 3, "the new line, then two spaces")
    }

    // MARK: Typing

    private func typed(_ character: Character, _ fixture: String) -> String? {
        let (text, selection) = caret(fixture)
        guard let result = apply(TypstAutoEdit.typing(character, in: text as NSString, selection: selection), to: text) else { return nil }
        return (result.text as NSString).replacingCharacters(in: NSRange(location: result.selection.location, length: 0), with: "|")
    }

    func testAnOpenerBringsItsCloser() {
        XCTAssertEqual(typed("(", "f|"), "f(|)")
        XCTAssertEqual(typed("[", "|"), "[|]")
        XCTAssertEqual(typed("{", "#let x = |"), "#let x = {|}")
        XCTAssertEqual(typed("(", "a |\nb"), "a (|)\nb")
    }

    func testBeforeAWordAnOpenerIsJustABracket() {
        XCTAssertNil(typed("(", "|word"))
        XCTAssertNil(typed("[", "|1"))
    }

    func testInsideAPairOrBeforeACloserItStillPairs() {
        XCTAssertEqual(typed("(", "(|)"), "((|))")
        XCTAssertEqual(typed("{", "f(|)"), "f({|})")
        XCTAssertEqual(typed("(", "|\"x\""), "(|)\"x\"")
    }

    func testACloserStepsOverTheSameCloser() {
        XCTAssertEqual(typed(")", "f(x|)"), "f(x)|")
        XCTAssertEqual(typed("]", "[a|]"), "[a]|")
        XCTAssertEqual(typed("}", "{|}"), "{}|")
        XCTAssertNil(typed(")", "f(x|"), "nothing to step over")
        XCTAssertNil(typed(")", "f(x|]"), "a different closer")
    }

    func testASelectionIsWrappedAndStaysSelected() {
        let edit = TypstAutoEdit.typing("(", in: "say hi now" as NSString, selection: NSRange(location: 4, length: 2))!
        XCTAssertEqual(("say hi now" as NSString).replacingCharacters(in: edit.range, with: edit.text), "say (hi) now")
        XCTAssertEqual(edit.selection, NSRange(location: 5, length: 2))
    }

    func testQuotes() {
        XCTAssertEqual(typed("\"", "x = |"), "x = \"|\"")
        XCTAssertEqual(typed("\"", "\"abc|\""), "\"abc\"|", "steps over the closing quote")
        XCTAssertEqual(typed("\"", "(|)"), "(\"|\")")
        XCTAssertNil(typed("\"", "5|"), "after a digit it is an inch mark")
        XCTAssertNil(typed("\"", "word|"), "after a letter it closes a quote")
        XCTAssertNil(typed("\"", "|word"), "before a word")
        let wrap = TypstAutoEdit.typing("\"", in: "a bc d" as NSString, selection: NSRange(location: 2, length: 2))!
        XCTAssertEqual(("a bc d" as NSString).replacingCharacters(in: wrap.range, with: wrap.text), "a \"bc\" d")
    }

    func testOtherCharactersAreLeftAlone() {
        XCTAssertNil(typed("a", "x|"))
        XCTAssertNil(typed("$", "x|"))
        XCTAssertNil(typed("<", "x|"))
    }

    // MARK: Backspace

    private func backspace(_ fixture: String) -> String? {
        let (text, selection) = caret(fixture)
        guard let result = apply(TypstAutoEdit.backspace(in: text as NSString, selection: selection), to: text) else { return nil }
        return (result.text as NSString).replacingCharacters(in: NSRange(location: result.selection.location, length: 0), with: "|")
    }

    func testBackspaceBetweenAPairRemovesBoth() {
        XCTAssertEqual(backspace("f(|)"), "f|")
        XCTAssertEqual(backspace("[|]"), "|")
        XCTAssertEqual(backspace("{|}"), "|")
        XCTAssertEqual(backspace("x = \"|\""), "x = |")
    }

    func testBackspaceElsewhereIsPlain() {
        XCTAssertNil(backspace("f(a|)"))
        XCTAssertNil(backspace("(|]"))
        XCTAssertNil(backspace("|()"))
        XCTAssertNil(backspace("abc|"))
        XCTAssertNil(TypstAutoEdit.backspace(in: "()" as NSString, selection: NSRange(location: 1, length: 1)), "a selection deletes itself")
    }
}

/// In the real text view: the key paths, and one undo step each.
@MainActor
final class TypstAutoEditInViewTests: XCTestCase {
    @MainActor
    private struct Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let window: NSWindow
        var textView: NSTextView { controller.textView! }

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

        /// A key press: no replacement range, as AppKit sends it.
        func type(_ s: String) { textView.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        var text: String { textView.string }
        var selection: NSRange { textView.selectedRange() }
    }

    func testTypingAnOpenerMakesAPairWithTheCaretInside() {
        let rig = Rig()
        rig.type("(")
        XCTAssertEqual(rig.text, "()")
        XCTAssertEqual(rig.selection, NSRange(location: 1, length: 0))
        XCTAssertEqual(rig.buffer.text, "()", "the buffer follows")
        XCTAssertTrue(rig.buffer.isDirty)
    }

    func testTypingThroughAPairLeavesNoExtraCloser() {
        let rig = Rig()
        for c in ["#", "f", "(", "x", ")"] { rig.type(c) }
        XCTAssertEqual(rig.text, "#f(x)")
        XCTAssertEqual(rig.selection, NSRange(location: 5, length: 0))
    }

    func testAPairIsOneUndoStep() {
        let rig = Rig(text: "f")
        rig.type("(")
        XCTAssertEqual(rig.text, "f()")
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.text, "f", "one undo removes both brackets")
    }

    func testTabAndShiftTabOnASelectionIndentAndOutdentItAsOneUndoStep() {
        let rig = Rig(text: "a\nb\nc", caret: 0)
        rig.textView.setSelectedRange(NSRange(location: 0, length: 5))
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.text, "  a\n  b\n  c")
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.text, "a\nb\nc", "one undo undoes the whole indent")
        rig.textView.setSelectedRange(NSRange(location: 0, length: 5))
        rig.textView.insertTab(nil)
        rig.textView.insertBacktab(nil)
        XCTAssertEqual(rig.text, "a\nb\nc", "Shift-Tab takes the level off")
    }

    private func marks(_ rig: Rig) -> [NSRange]? { (rig.textView as? TypstSourceTextView)?.bracketSpans }

    func testTheCaretNextToABracketMarksItAndItsPartner() {
        let rig = Rig(text: "f(ab)", caret: 0)
        rig.textView.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertEqual(marks(rig), [NSRange(location: 1, length: 1), NSRange(location: 4, length: 1)])
        rig.textView.setSelectedRange(NSRange(location: 3, length: 0))
        XCTAssertEqual(marks(rig), [])
    }

    func testTheBracketUnderTheMouseWinsOverTheCaretsAndLetsGo() {
        let rig = Rig(text: "(a) [b]", caret: 0)
        rig.textView.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertEqual(marks(rig)?.first, NSRange(location: 0, length: 1))
        (rig.textView as? TypstSourceTextView)?.hover(bracketAt: 4)
        XCTAssertEqual(marks(rig), [NSRange(location: 4, length: 1), NSRange(location: 6, length: 1)])
        (rig.textView as? TypstSourceTextView)?.hover(bracketAt: nil)
        XCTAssertEqual(marks(rig)?.first, NSRange(location: 0, length: 1))
    }

    func testTypingTheCloserMarksThePairAtOnce() {
        let rig = Rig(text: "(a", caret: 2)
        rig.textView.insertText("]", replacementRange: NSRange(location: 2, length: 0))
        XCTAssertEqual(marks(rig), [], "a closer of another kind has no partner")
        rig.textView.insertText(")", replacementRange: NSRange(location: 3, length: 0))
        XCTAssertEqual(marks(rig)?.count, 2)
    }

    func testTabOnACaretStillTypesATab() {
        let rig = Rig(text: "ab", caret: 1)
        rig.textView.insertTab(nil)
        XCTAssertEqual(rig.text, "a\tb")
    }

    func testReturnIndentsAndSplitsAPair() {
        let rig = Rig(text: "  #let f() = {}", caret: 14)
        rig.textView.insertNewline(nil)
        XCTAssertEqual(rig.text, "  #let f() = {\n    \n  }")
        XCTAssertEqual(rig.selection, NSRange(location: 19, length: 0))
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.text, "  #let f() = {}", "and it is one undo step")
    }

    func testBackspaceBetweenAPairRemovesBothAndUndoBringsThemBack() {
        let rig = Rig(text: "x()", caret: 2)
        rig.textView.deleteBackward(nil)
        XCTAssertEqual(rig.text, "x")
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.text, "x()")
    }

    func testPlainBackspaceAndPlainTypingAreUntouched() {
        let rig = Rig(text: "abc", caret: 3)
        rig.textView.deleteBackward(nil)
        XCTAssertEqual(rig.text, "ab")
        rig.type("z")
        XCTAssertEqual(rig.text, "abz")
    }

    func testAPasteAndAnInsertionWithARangeAreNotHelped() {
        let rig = Rig()
        rig.type("(a")                                                       // two characters: a paste
        XCTAssertEqual(rig.text, "(a")
        rig.textView.insertText("(", replacementRange: NSRange(location: 0, length: 0))   // programmatic, with a range
        XCTAssertEqual(rig.text, "((a")
    }

    func testADecoratedViewKeepsItsSpansAcrossAHelpedEdit() {
        let rig = Rig(text: "ab \ncdefgh\n", caret: 2)
        (rig.textView as! TypstSourceTextView).matchSpans = [TypstMatchSpan(range: NSRange(location: 6, length: 2), isCurrent: true)]
        rig.textView.setSelectedRange(NSRange(location: 3, length: 0))
        rig.type("(")
        XCTAssertEqual((rig.textView as! TypstSourceTextView).matchSpans.map(\.range), [NSRange(location: 8, length: 2)],
                       "a pair of two characters moves it by two")
    }
}

final class TypstAutoEditIndentTests: XCTestCase {
    private func run(_ text: String, _ sel: NSRange, outdent: Bool = false) -> (text: String, selection: NSRange)? {
        let ns = text as NSString
        guard let edit = outdent ? TypstAutoEdit.outdent(in: ns, selection: sel) : TypstAutoEdit.indent(in: ns, selection: sel) else { return nil }
        return (ns.replacingCharacters(in: edit.range, with: edit.text), edit.selection)
    }

    func testTabIndentsEveryLineOfAMultiLineSelection() {
        let r = run("a\nb\nc", NSRange(location: 0, length: 5))
        XCTAssertEqual(r?.text, "  a\n  b\n  c")
        XCTAssertEqual(r?.selection, NSRange(location: 2, length: 9))
    }

    func testTabTouchesWholeLinesEvenWhenTheSelectionStartsMidLine() {
        XCTAssertEqual(run("abc\ndef\nghi", NSRange(location: 2, length: 5))?.text, "  abc\n  def\nghi")
    }

    func testASelectionEndingAtALineStartLeavesThatLineAlone() {
        XCTAssertEqual(run("a\nb\nc", NSRange(location: 0, length: 4))?.text, "  a\n  b\nc")
    }

    func testEmptyLinesAreNotIndented() {
        XCTAssertEqual(run("a\n\nb", NSRange(location: 0, length: 4))?.text, "  a\n\n  b")
    }

    func testTabOnACaretOrASingleLineSelectionIsLeftToTheKey() {
        XCTAssertNil(run("abc", NSRange(location: 1, length: 0)))
        XCTAssertNil(run("abc def", NSRange(location: 1, length: 3)))
        XCTAssertNil(run("abc\ndef", NSRange(location: 0, length: 4)), "one whole line, ending at the next line's start")
    }

    func testTabsAreKeptWhereTheLinesUseThem() {
        XCTAssertEqual(run("\ta\n\tb", NSRange(location: 0, length: 5))?.text, "\t\ta\n\t\tb")
    }

    func testShiftTabTakesOneLevelOff() {
        let r = run("    a\n  b\nc", NSRange(location: 0, length: 11), outdent: true)
        XCTAssertEqual(r?.text, "  a\nb\nc")
    }

    func testShiftTabTakesOnlyWhatIsThere() {
        XCTAssertEqual(run(" a\n b", NSRange(location: 0, length: 5), outdent: true)?.text, "a\nb")
        XCTAssertEqual(run("\ta\n\t\tb", NSRange(location: 0, length: 6), outdent: true)?.text, "a\n\tb")
    }

    func testShiftTabWorksOnACaretLine() {
        let r = run("  ab", NSRange(location: 3, length: 0), outdent: true)
        XCTAssertEqual(r?.text, "ab")
        XCTAssertEqual(r?.selection, NSRange(location: 1, length: 0))
    }

    func testShiftTabWithNothingToRemoveIsLeftAlone() {
        XCTAssertNil(run("a\nb", NSRange(location: 0, length: 3), outdent: true))
    }

    func testShiftTabWithTheCaretInsideTheIndentationGoesToTheLineStart() {
        XCTAssertEqual(run("    ab", NSRange(location: 1, length: 0), outdent: true)?.selection, NSRange(location: 0, length: 0))
    }

    func testIndentThenOutdentRestoresTheText() {
        let text = "a\n  b\n\nc"
        let indented = run(text, NSRange(location: 0, length: (text as NSString).length))!
        XCTAssertEqual(run(indented.text, indented.selection, outdent: true)?.text, text)
    }
}
