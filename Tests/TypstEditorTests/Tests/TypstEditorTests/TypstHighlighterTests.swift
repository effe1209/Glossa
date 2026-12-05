import AppKit
import TypstCore
import XCTest
@testable import TypstEditor

@MainActor
final class TypstHighlighterTests: XCTestCase {
    // MARK: Rig

    @MainActor
    private struct Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let scrollView: NSScrollView
        var textView: NSTextView { controller.textView! }
        var highlighter: TypstHighlighter { controller.highlighter }

        init(text: String) {
            buffer = TypstBuffer(text: text, fidelity: .utf8LF)
            controller = TypstSourceEditorController(buffer: buffer)
            scrollView = controller.makeScrollView()
            scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            scrollView.layoutSubtreeIfNeeded()
            controller.highlighter.quickDelay = .milliseconds(5)
            controller.highlighter.fullDelay = .milliseconds(20)
            controller.update(scrollView, text: buffer.text, fontSize: 14, topInset: 0, appearanceName: nil,
                              reveal: SourceLineReveal(line: 0, token: 0))
        }

        func color(at location: Int) -> NSColor? {
            textView.renderingAttribute(.foregroundColor, at: location) as? NSColor
        }

        func settle() async { await highlighter.waitUntilIdle() }
    }

    private func tag(_ tag: TypstHighlightTag, in text: String, of needle: String) -> Bool {
        let range = (text as NSString).range(of: needle)
        return TypstHighlighter.runs(in: text, utf16: nil).contains { $0.tag == tag && NSIntersectionRange($0.range, range).length > 0 }
    }

    private func same(_ a: NSColor?, _ b: NSColor?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        let lhs = a.usingColorSpace(.sRGB), rhs = b.usingColorSpace(.sRGB)
        return lhs == rhs
    }

    // MARK: Categories (one fixture each)

    func testEveryCategoryGetsItsTag() {
        let text = """
        = Title
        // note
        - item
        #let x = 1
        #f("s")
        $ a + b $
        *bold* _it_ `raw` <lab> @lab
        """
        XCTAssertTrue(tag(.heading, in: text, of: "Title"))
        XCTAssertTrue(tag(.comment, in: text, of: "// note"))
        XCTAssertTrue(tag(.listMarker, in: text, of: "- item".prefix(1).description))
        XCTAssertTrue(tag(.keyword, in: text, of: "let"))
        XCTAssertTrue(tag(.number, in: text, of: "1"))
        XCTAssertTrue(tag(.function, in: text, of: "f("))
        XCTAssertTrue(tag(.string, in: text, of: "\"s\""))
        XCTAssertTrue(tag(.mathDelimiter, in: text, of: "$ a"))
        XCTAssertTrue(tag(.strong, in: text, of: "bold"))
        XCTAssertTrue(tag(.emph, in: text, of: "_it_"))
        XCTAssertTrue(tag(.raw, in: text, of: "raw"))
        XCTAssertTrue(tag(.label, in: text, of: "<lab>"))
        XCTAssertTrue(tag(.ref, in: text, of: "@lab"))
    }

    func testEveryTagTheCoreCanReturnHasADecisionInTheTheme() {
        // Plain on purpose: punctuation only.
        let plain: Set<TypstHighlightTag> = [.punctuation]
        let all: [TypstHighlightTag] = [.comment, .punctuation, .escape, .strong, .emph, .link, .raw, .label, .ref,
            .heading, .listMarker, .listTerm, .mathDelimiter, .mathOperator, .mathGroupingParens, .keyword,
            .operator, .number, .string, .function, .interpolated, .error]
        for t in all {
            XCTAssertEqual(TypstHighlightTheme.color(for: t) == nil, plain.contains(t), t.rawValue)
        }
    }

    func testTheThemeReadsInLightAndDark() {
        for tag in TypstHighlightTheme.coloredTags {
            let color = TypstHighlightTheme.color(for: tag)!
            var light: NSColor?, dark: NSColor?
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { light = color.usingColorSpace(.sRGB) }
            NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { dark = color.usingColorSpace(.sRGB) }
            XCTAssertNotEqual(light, dark, tag.rawValue)
        }
    }

    func testRunsAreInUTF16UnitsAfterEmoji() {
        let text = "😀😀 #let x = 1"
        let runs = TypstHighlighter.runs(in: text, utf16: nil)
        let keyword = (text as NSString).range(of: "#let")
        XCTAssertTrue(runs.contains { $0.tag == .keyword && $0.range == keyword })
    }

    func testARegionReturnsOnlyItsRuns() {
        let text = "#let a = 1\n#let b = 2\n"
        let second = (text as NSString).range(of: "#let b = 2\n")
        let runs = TypstHighlighter.runs(in: text, utf16: second)
        XCTAssertFalse(runs.isEmpty)
        XCTAssertTrue(runs.allSatisfy { NSLocationInRange($0.range.location, second) })
    }

    // MARK: In the view

    func testTheViewIsColoredOnceItIsMade() async {
        let rig = Rig(text: "#let x = 1\nplain\n")
        await rig.settle()
        let keyword = (rig.textView.string as NSString).range(of: "let").location
        XCTAssertTrue(same(rig.color(at: keyword), TypstHighlightTheme.color(for: .keyword)))
        let plain = (rig.textView.string as NSString).range(of: "plain").location
        XCTAssertTrue(same(rig.color(at: plain), nil))
    }

    func testTypingRecolorsTheEditedLine() async {
        let rig = Rig(text: "let x\n")
        await rig.settle()
        XCTAssertTrue(same(rig.color(at: 0), nil))
        rig.textView.insertText("#", replacementRange: NSRange(location: 0, length: 0))
        await rig.settle()
        XCTAssertTrue(same(rig.color(at: 1), TypstHighlightTheme.color(for: .keyword)))
    }

    func testAnOpenedCommentRecolorsTextFarBelow() async {
        let lines = (0..<40).map { "#let v\($0) = \($0)" }.joined(separator: "\n") + "\n"
        let rig = Rig(text: lines)
        await rig.settle()
        let last = (lines as NSString).range(of: "let v39").location
        XCTAssertTrue(same(rig.color(at: last), TypstHighlightTheme.color(for: .keyword)))
        rig.textView.insertText("/*", replacementRange: NSRange(location: 0, length: 0))
        await rig.settle()
        XCTAssertTrue(same(rig.color(at: last + 2), TypstHighlightTheme.color(for: .comment)),
                      "the full pass reaches text the edit did not touch")
    }

    func testUndoRecolors() async {
        let rig = Rig(text: "x\n")
        await rig.settle()
        rig.textView.insertText("#let ", replacementRange: NSRange(location: 0, length: 0))
        await rig.settle()
        XCTAssertTrue(same(rig.color(at: 1), TypstHighlightTheme.color(for: .keyword)))
        rig.buffer.undo.manager.undo()
        await rig.settle()
        XCTAssertEqual(rig.textView.string, "x\n")
        XCTAssertTrue(same(rig.color(at: 0), nil))
    }

    func testAnOutsideReloadIsColored() async {
        let rig = Rig(text: "a\n")
        await rig.settle()
        rig.controller.update(rig.scrollView, text: "#let y = 2\n", fontSize: 14, topInset: 0, appearanceName: nil,
                              reveal: SourceLineReveal(line: 0, token: 0))
        await rig.settle()
        XCTAssertTrue(same(rig.color(at: 1), TypstHighlightTheme.color(for: .keyword)))
    }

    func testColoringNeverTouchesTheBufferOrItsUndo() async {
        let rig = Rig(text: "#let x = 1\n")
        await rig.settle()
        XCTAssertFalse(rig.buffer.isDirty)
        XCTAssertEqual(rig.buffer.text, "#let x = 1\n")
        XCTAssertFalse(rig.buffer.undo.manager.canUndo)
    }

    func testTypingRightAfterTheEditKeepsTheSelection() async {
        let rig = Rig(text: "ab\n")
        rig.textView.setSelectedRange(NSRange(location: 2, length: 0))
        rig.textView.insertText("c", replacementRange: NSRange(location: 2, length: 0))
        let selection = rig.textView.selectedRange()
        await rig.settle()
        XCTAssertEqual(rig.textView.selectedRange(), selection)
    }

    func testAStaleResultIsDropped() async {
        let rig = Rig(text: "x\n")
        rig.highlighter.quickDelay = .milliseconds(30)
        rig.textView.insertText("#let ", replacementRange: NSRange(location: 0, length: 0))
        rig.textView.insertText("zz ", replacementRange: NSRange(location: 0, length: 0))
        await rig.settle()
        let text = rig.textView.string as NSString
        let keyword = text.range(of: "let").location
        XCTAssertTrue(same(rig.color(at: keyword), TypstHighlightTheme.color(for: .keyword)), rig.textView.string)
    }

    func testABigFileIsColoredInSlices() async {
        let text = (0..<3000).map { "#let v\($0) = \"s\"" }.joined(separator: "\n") + "\n"
        let rig = Rig(text: text)
        rig.highlighter.sliceSize = 500
        rig.highlighter.highlightAll()
        await rig.settle()
        let tail = (text as NSString).range(of: "let v2999").location
        XCTAssertTrue(same(rig.color(at: tail), TypstHighlightTheme.color(for: .keyword)))
    }

    // MARK: Edits that remove color, undo, bookkeeping

    func testDeletingTheMarkerRemovesTheColor() async {
        let rig = Rig(text: "#let x\n")
        await rig.settle()
        XCTAssertTrue(same(rig.color(at: 0), TypstHighlightTheme.color(for: .keyword)))
        rig.textView.insertText("", replacementRange: NSRange(location: 0, length: 1))
        await rig.settle()
        XCTAssertTrue(same(rig.color(at: 0), nil), "a line that stopped being code is plain again")
    }

    func testUndoBringsTheColorBack() async {
        let rig = Rig(text: "#let x\n")
        await rig.settle()
        rig.textView.insertText("", replacementRange: NSRange(location: 0, length: 1))
        await rig.settle()
        rig.buffer.undo.manager.undo()
        await rig.settle()
        XCTAssertEqual(rig.textView.string, "#let x\n")
        XCTAssertTrue(same(rig.color(at: 0), TypstHighlightTheme.color(for: .keyword)))
    }

    func testTheDirtyLinesFollowLaterEdits() {
        let highlighter = TypstHighlighter()
        highlighter.noteEdit(range: NSRange(location: 10, length: 0), replacementLength: 3)
        XCTAssertEqual(highlighter.pending, NSRange(location: 10, length: 3))
        // Two characters typed before them push them along; the lines stay covered.
        highlighter.noteEdit(range: NSRange(location: 0, length: 0), replacementLength: 2)
        XCTAssertEqual(highlighter.pending, NSRange(location: 0, length: 15))
        // An edit after them leaves them where they are and joins them.
        highlighter.noteEdit(range: NSRange(location: 30, length: 0), replacementLength: 1)
        XCTAssertEqual(highlighter.pending, NSRange(location: 0, length: 31))
    }

    func testAResultForTextThatMovedOnIsDropped() async {
        let rig = Rig(text: "x\n")
        await rig.settle()
        var once = true
        let view = rig.textView
        rig.highlighter.beforeApply = {
            guard once else { return }
            once = false
            view.insertText("#let ", replacementRange: NSRange(location: 0, length: 0))
        }
        rig.textView.insertText("a", replacementRange: NSRange(location: 0, length: 0))
        await rig.settle()
        XCTAssertGreaterThanOrEqual(rig.highlighter.droppedResults, 1)
        XCTAssertTrue(same(rig.color(at: 1), TypstHighlightTheme.color(for: .keyword)), "and the newer text is colored")
    }

    /// The longest the main thread is held while a 5,000-line file is colored, edited and colored again. About 18 ms
    /// here, below the 22 ms that typing in the same text view costs with no coloring at all (the layout of the
    /// edit), so the bound is a guard against a pass that holds the thread, not a frame budget.
    func testTheMainThreadIsNeverHeldLongOnA5000LineFile() async {
        let text = (0..<5000).map { i in
            i % 5 == 0 ? "= Heading \(i) // note" : "#let value\(i) = (\(i), \"text \(i)\") // c $x^2$ *s* _e_"
        }.joined(separator: "\n") + "\n"
        let rig = Rig(text: text)
        rig.highlighter.fullDelay = .milliseconds(20)
        await rig.settle()
        var longest: Double = 0, last = ContinuousClock.now, running = true
        let ticker = Task { @MainActor in
            while running {
                try? await Task.sleep(for: .milliseconds(2))
                let now = ContinuousClock.now
                longest = max(longest, Double((now - last).components.attoseconds) / 1e15)
                last = now
            }
        }
        last = .now
        for i in 0..<6 {
            rig.textView.insertText("#", replacementRange: NSRange(location: 2000 + i, length: 0))
            try? await Task.sleep(for: .milliseconds(30))
        }
        rig.highlighter.highlightAll()
        await rig.settle()
        running = false
        await ticker.value
        print("LONGEST_MAIN_GAP_MS", longest)
        XCTAssertLessThan(longest, 50, "no slice of the work holds the main thread for long")
    }

    // MARK: Passes are not repeated

    func testTypingLettersWithoutPausesRunsNoPassAndAPauseRunsExactlyOne() async {
        let rig = Rig(text: "x\n")
        await rig.settle()
        // A burst: every key restarts the short wait. Letters cannot change colors elsewhere, so no full pass follows.
        rig.highlighter.quickDelay = .milliseconds(50)
        rig.highlighter.fullDelay = .milliseconds(300)
        var passes = 0
        rig.highlighter.beforeApply = { passes += 1 }
        for i in 0..<20 {
            rig.textView.insertText("a", replacementRange: NSRange(location: i, length: 0))
            try? await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(passes, 0, "every key restarts the wait, so nothing is recolored mid-burst")
        await rig.settle()
        XCTAssertEqual(passes, 1, "one pass for the changed lines, and none for the whole text")
        XCTAssertFalse(rig.highlighter.needsFullPass)
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(passes, 1, "nothing runs again once the text is quiet")
    }

    func testTypingADelimiterAddsTheFullPassAndNothingMore() async {
        let rig = Rig(text: "x\n")
        await rig.settle()
        rig.highlighter.quickDelay = .milliseconds(50)
        rig.highlighter.fullDelay = .milliseconds(300)
        var passes = 0
        rig.highlighter.beforeApply = { passes += 1 }
        for (i, key) in ["a", "b", "(", "c"].enumerated() {
            rig.textView.insertText(key, replacementRange: NSRange(location: i, length: 0))
            try? await Task.sleep(for: .milliseconds(15))
        }
        await rig.settle()
        XCTAssertEqual(passes, 2, "one pass for the changed lines, one for the whole text, and no more")
        XCTAssertFalse(rig.highlighter.needsFullPass)
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(passes, 2)
    }

    func testOnlyLettersDigitsAndBlanksCannotChangeColorsFarAway() {
        XCTAssertFalse(TypstHighlighter.editIsStructural(removed: "", inserted: "a"))
        XCTAssertFalse(TypstHighlighter.editIsStructural(removed: "word", inserted: "Parola 42"))
        XCTAssertFalse(TypstHighlighter.editIsStructural(removed: "à", inserted: "  \t"))
        for key in ["/", "*", "$", "`", "\"", "#", "[", "]", "(", ")", "{", "}", "\\", "_", "<", ">", "@", "=", "-", "\n"] {
            XCTAssertTrue(TypstHighlighter.editIsStructural(removed: "", inserted: key), "inserting \(key.debugDescription)")
            XCTAssertTrue(TypstHighlighter.editIsStructural(removed: key, inserted: "a"), "deleting \(key.debugDescription)")
        }
    }

    func testTheColorsFollowTheTypingInsteadOfWaitingForAPause() async {
        let rig = Rig(text: "x\n")
        await rig.settle()
        // The real delays. Keys every 30 ms for a second: the first one is colored while the reader is still typing.
        let real = TypstHighlighter()
        XCTAssertLessThanOrEqual(real.quickDelay, .milliseconds(20), "about a frame")
        rig.highlighter.quickDelay = real.quickDelay
        rig.highlighter.fullDelay = real.fullDelay
        let start = ("x\n" as NSString).length
        var coloredWhileTyping = false
        for i in 0..<34 {
            rig.textView.insertText(i == 0 ? "#let" : "z", replacementRange: NSRange(location: start + (i == 0 ? 0 : 3 + i), length: 0))
            try? await Task.sleep(for: .milliseconds(30))
            if rig.color(at: start) != nil { coloredWhileTyping = i < 33; break }
        }
        XCTAssertTrue(coloredWhileTyping, "no pause was needed")
    }

    func testAnEditDuringTheFullPassDropsItAndTheNewerOneRunsOnce() async {
        let rig = Rig(text: "x\n")
        await rig.settle()
        var passes = 0, edited = false
        let view = rig.textView
        rig.highlighter.beforeApply = {
            passes += 1
            // The second result to arrive (the whole-text pass) finds the text changed.
            if passes == 2, !edited { edited = true; view.insertText("#let ", replacementRange: NSRange(location: 0, length: 0)) }
        }
        view.insertText("(", replacementRange: NSRange(location: 0, length: 0))
        await rig.settle()
        XCTAssertGreaterThanOrEqual(rig.highlighter.droppedResults, 1)
        XCTAssertEqual(passes, 4, "dirty + full (dropped), then dirty + full for the newer text")
        XCTAssertTrue(same(rig.color(at: 1), TypstHighlightTheme.color(for: .keyword)))
    }

    func testAnEditBetweenSlicesStopsTheOldPass() async {
        let text = (0..<400).map { "#let v\($0) = \"s\"" }.joined(separator: "\n") + "\n"
        let rig = Rig(text: text)
        rig.highlighter.sliceSize = 100
        rig.highlighter.highlightAll()
        await rig.settle()
        let total = TypstHighlighter.runs(in: text, utf16: nil).count
        let slicesPerPass = (total + 99) / 100
        var slices = 0, edited = false
        let view = rig.textView
        rig.highlighter.afterSlice = {
            slices += 1
            if !edited { edited = true; view.insertText("z", replacementRange: NSRange(location: 0, length: 0)) }
        }
        rig.highlighter.highlightAll()
        await rig.settle()
        XCTAssertLessThanOrEqual(slices, 1 + slicesPerPass + 1, "the interrupted pass applied one slice and no more")
    }
}
