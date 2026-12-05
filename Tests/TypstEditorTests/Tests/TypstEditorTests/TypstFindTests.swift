import AppKit
import Observation
import XCTest
@testable import TypstEditor

/// Records what the driver asks of the editor, and applies replacements to a plain string.
@MainActor
private final class FakeTarget: TypstFindTarget {
    var text: String
    var shown: [(ranges: [NSRange], current: Int?, scroll: Bool)] = []
    var cleared = 0
    var replacements: [(ranges: [NSRange], string: String, name: String)] = []
    init(text: String) { self.text = text }

    func showFindMatches(_ ranges: [NSRange], current: Int?, scrollToCurrent: Bool) {
        shown.append((ranges, current, scrollToCurrent))
    }
    func clearFindMatches() { cleared += 1 }
    func replaceFindMatches(_ ranges: [NSRange], with string: String, actionName: String) -> Bool {
        replacements.append((ranges, string, actionName))
        var ns = text as NSString
        for range in ranges.reversed() { ns = ns.replacingCharacters(in: range, with: string) as NSString }
        text = ns as String
        return true
    }
}

@MainActor
final class TypstFindDriverTests: XCTestCase {
    private func rig(_ text: String) -> (driver: TypstFindDriver, target: FakeTarget) {
        let target = FakeTarget(text: text)
        let driver = TypstFindDriver { target.text }
        driver.queryDelay = .milliseconds(5)
        driver.sourceDelay = .milliseconds(5)
        driver.attach(target)
        return (driver, target)
    }

    // MARK: Matching

    func testMatchingIsCaseInsensitiveLiteralAndNonOverlapping() {
        XCTAssertEqual(TypstFindDriver.matchRanges(of: "ab", in: "AB ab aB xab"),
                       [NSRange(location: 0, length: 2), NSRange(location: 3, length: 2), NSRange(location: 6, length: 2), NSRange(location: 10, length: 2)])
        XCTAssertEqual(TypstFindDriver.matchRanges(of: "aa", in: "aaaaa").count, 2, "no overlap")
        XCTAssertEqual(TypstFindDriver.matchRanges(of: "a.c", in: "abc a.c").count, 1, "a dot is a dot, not a pattern")
        XCTAssertTrue(TypstFindDriver.matchRanges(of: "", in: "abc").isEmpty)
    }

    func testRangesAreUTF16UnitsAroundEmoji() {
        let text = "😀 café 😀 cafe"
        let ranges = TypstFindDriver.matchRanges(of: "😀", in: text)
        XCTAssertEqual(ranges, [NSRange(location: 0, length: 2), NSRange(location: 8, length: 2)])
        XCTAssertEqual(TypstFindDriver.matchRanges(of: "caf", in: text), [NSRange(location: 3, length: 3), NSRange(location: 11, length: 3)])
        XCTAssertEqual((text as NSString).substring(with: ranges[1]), "😀")
    }

    // MARK: Searching and stepping

    func testASearchFindsAllAndFocusesTheFirst() {
        let (driver, target) = rig("one two one two one")
        driver.setQuery("one")
        driver.runSearch()
        XCTAssertEqual(driver.resultCount, 3)
        XCTAssertEqual(driver.currentMatch, 1)
        XCTAssertEqual(driver.resultStatus, "1 of 3")
        XCTAssertEqual(driver.currentMatchText, "one")
        XCTAssertEqual(target.shown.last?.ranges.count, 3)
        XCTAssertEqual(target.shown.last?.current, 0)
        XCTAssertEqual(target.shown.last?.scroll, true)
    }

    func testNextAndPreviousWrapAround() {
        let (driver, _) = rig("x x x")
        driver.setQuery("x"); driver.runSearch()
        driver.next(); XCTAssertEqual(driver.currentMatch, 2)
        driver.next(); driver.next(); XCTAssertEqual(driver.currentMatch, 1, "wraps to the first")
        driver.previous(); XCTAssertEqual(driver.currentMatch, 3, "and back to the last")
    }

    func testNoMatchesSaysSoAndClearsTheHighlights() {
        let (driver, target) = rig("abc")
        driver.setQuery("zzz"); driver.runSearch()
        XCTAssertEqual(driver.resultCount, 0)
        XCTAssertFalse(driver.hasResults)
        XCTAssertEqual(driver.resultStatus, "No results")
        XCTAssertGreaterThan(target.cleared, 0)
        XCTAssertNil(driver.currentMatchText)
    }

    func testAnEmptyQueryClearsEverything() {
        let (driver, target) = rig("abc abc")
        driver.setQuery("abc"); driver.runSearch()
        driver.setQuery(""); driver.runSearch()
        XCTAssertEqual(driver.resultCount, 0)
        XCTAssertEqual(driver.query, "")
        XCTAssertGreaterThan(target.cleared, 0)
    }

    func testSteppingAfterTheTextChangedSearchesAgain() {
        let (driver, target) = rig("a b a")
        driver.setQuery("a"); driver.runSearch()
        XCTAssertEqual(driver.resultCount, 2)
        target.text = "a b a a a"
        driver.next()
        XCTAssertEqual(driver.resultCount, 4, "found again over the new text")
    }

    func testScheduledSearchWaitsThenFinds() async throws {
        let (driver, target) = rig("hello world hello")
        driver.setQuery("hello")
        driver.scheduleSearch()
        XCTAssertTrue(driver.isSearching)
        XCTAssertEqual(driver.resultCount, 0)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(driver.isSearching)
        XCTAssertEqual(driver.resultCount, 2)
        XCTAssertEqual(target.shown.last?.scroll, true)
    }

    func testTheBarIsToldWhenASearchFinishes() async throws {
        let (driver, _) = rig("hello hello")
        driver.setQuery("hello")
        driver.scheduleSearch()
        var changed = false
        // What the bar reads while the search is still running.
        withObservationTracking({ _ = driver.resultStatus; _ = driver.resultCount }, onChange: { changed = true })
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(changed, "the status line is redrawn when the matches arrive")
        XCTAssertEqual(driver.resultStatus, "1 of 2")
    }

    func testAStaleScheduledSearchIsDropped() async throws {
        let (driver, _) = rig("alpha beta alpha")
        driver.setQuery("alpha"); driver.scheduleSearch()
        driver.setQuery("beta"); driver.scheduleSearch()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(driver.resultCount, 1)
        XCTAssertEqual(driver.currentMatchText, "beta")
    }

    func testAQueryAlreadyAnsweredKeepsTheReadersPlace() {
        let (driver, _) = rig("x x x")
        driver.setQuery("x"); driver.runSearch(); driver.next()
        driver.scheduleSearch()   // the bar reports the same query again
        XCTAssertEqual(driver.currentMatch, 2)
    }

    // MARK: Replacing

    func testReplaceCurrentChangesOneMatchAndMovesOn() {
        let (driver, target) = rig("cat dog cat dog cat")
        driver.setQuery("cat"); driver.runSearch()
        driver.setReplacement("bird")
        XCTAssertTrue(driver.replaceCurrent())
        XCTAssertEqual(target.text, "bird dog cat dog cat")
        XCTAssertEqual(target.replacements.last?.name, "Replace")
        XCTAssertEqual(driver.resultCount, 2)
        XCTAssertEqual(driver.currentMatch, 1, "the next one, which is now the first cat")
        XCTAssertTrue(driver.replaceCurrent())
        XCTAssertEqual(target.text, "bird dog bird dog cat")
    }

    func testAReplacementContainingTheQueryDoesNotLoop() {
        let (driver, target) = rig("a a")
        driver.setQuery("a"); driver.runSearch()
        driver.setReplacement("aa")
        XCTAssertTrue(driver.replaceCurrent())
        XCTAssertEqual(target.text, "aa a")
        XCTAssertEqual(driver.currentMatchText, "a")
        XCTAssertEqual(driver.currentMatch, 3, "it moves past the inserted text, to the original second a")
        XCTAssertTrue(driver.replaceCurrent())
        XCTAssertEqual(target.text, "aa aa")
    }

    func testReplaceAllIsOneChangeWithTheCount() {
        let (driver, target) = rig("one two one two one")
        driver.setQuery("one"); driver.runSearch()
        driver.setReplacement("1")
        XCTAssertEqual(driver.replaceAll(), 3)
        XCTAssertEqual(target.text, "1 two 1 two 1")
        XCTAssertEqual(target.replacements.count, 1, "one request, so one undo step")
        XCTAssertEqual(target.replacements.last?.name, "Replace All")
        XCTAssertEqual(driver.resultCount, 0)
    }

    func testReplaceAllDoesNotScrollAnywhere() {
        let (driver, target) = rig("a a")
        driver.setQuery("a"); driver.runSearch()
        driver.setReplacement("aa")
        XCTAssertEqual(driver.replaceAll(), 2)
        XCTAssertEqual(target.text, "aa aa")
        XCTAssertEqual(target.shown.last?.ranges.count, 4, "the new matches are shown")
        XCTAssertEqual(target.shown.last?.scroll, false)
    }

    func testReplacingWithEmojiAndWithNothing() {
        let (driver, target) = rig("a-b-c")
        driver.setQuery("-"); driver.runSearch()
        driver.setReplacement("😀")
        XCTAssertEqual(driver.replaceAll(), 2)
        XCTAssertEqual(target.text, "a😀b😀c")
        driver.setQuery("😀"); driver.runSearch()
        driver.setReplacement("")
        XCTAssertEqual(driver.replaceAll(), 2)
        XCTAssertEqual(target.text, "abc")
    }

    func testNothingToReplaceDoesNothing() {
        let (driver, target) = rig("abc")
        driver.setQuery("zzz"); driver.runSearch()
        XCTAssertFalse(driver.replaceCurrent())
        XCTAssertEqual(driver.replaceAll(), 0)
        driver.setQuery(""); 
        XCTAssertFalse(driver.replaceCurrent())
        XCTAssertTrue(target.replacements.isEmpty)
    }

    func testAnEditorThatRefusesLeavesTheMatchesAlone() {
        let driver = TypstFindDriver { "a a" }
        driver.setQuery("a"); driver.runSearch()
        XCTAssertFalse(driver.replaceCurrent(), "no editor attached")
        XCTAssertEqual(driver.replaceAll(), 0)
        XCTAssertEqual(driver.resultCount, 2)
    }

    // MARK: Source changes and the editor coming and going

    func testAnEditRefreshesTheMatchesWithoutMovingTheReader() async throws {
        let (driver, target) = rig("x x x")
        driver.setQuery("x"); driver.runSearch(); driver.next()
        let before = target.shown.count
        target.text = "x x x x"
        driver.sourceChanged()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(driver.resultCount, 4)
        XCTAssertEqual(driver.currentMatch, 2, "same place")
        XCTAssertGreaterThan(target.shown.count, before)
        XCTAssertEqual(target.shown.last?.scroll, false, "and it did not scroll")
    }

    func testAnEditWithNoSearchOpenDoesNothing() async throws {
        let (driver, target) = rig("x")
        driver.sourceChanged()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(target.shown.isEmpty)
    }

    func testANewEditorGetsTheHighlightsOfTheOpenSearch() {
        let (driver, first) = rig("x x")
        driver.setQuery("x"); driver.runSearch()
        driver.detach(first)
        let second = FakeTarget(text: "x x")
        driver.attach(second)
        XCTAssertEqual(second.shown.last?.ranges.count, 2)
        XCTAssertEqual(second.shown.last?.scroll, false)
    }

    func testAnotherColumnTakingOverSilencesTheFirstAndSearchesItsText() async throws {
        let (driver, first) = rig("x x")
        driver.setQuery("x"); driver.runSearch()
        let second = FakeTarget(text: "x x")
        driver.attach(second)
        XCTAssertEqual(first.cleared, 1, "the column that lost the search stops showing matches")
        XCTAssertTrue(driver.isAttached(to: second))
        XCTAssertFalse(driver.isAttached(to: first))
        let count = first.shown.count
        driver.next()
        XCTAssertEqual(first.shown.count, count)
    }

    func testADetachedEditorHearsNothingMore() {
        let (driver, target) = rig("x")
        driver.setQuery("x"); driver.runSearch()
        driver.detach(target)
        let count = target.shown.count
        driver.next()
        XCTAssertEqual(target.shown.count, count)
    }
}

// MARK: - The real editor

@MainActor
final class TypstFindInEditorTests: XCTestCase {
    @MainActor
    private struct Rig {
        let buffer: TypstBuffer
        let controller: TypstSourceEditorController
        let scrollView: NSScrollView
        let driver: TypstFindDriver
        var textView: NSTextView { controller.textView! }

        init(text: String) {
            buffer = TypstBuffer(text: text, fidelity: .utf8LF)
            let buffer = buffer
            driver = TypstFindDriver { buffer.text }
            driver.queryDelay = .milliseconds(5)
            driver.sourceDelay = .milliseconds(10)
            controller = TypstSourceEditorController(buffer: buffer)
            controller.find = driver
            scrollView = controller.makeScrollView()
            scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
            scrollView.layoutSubtreeIfNeeded()
            controller.highlighter.quickDelay = .milliseconds(5)
            controller.highlighter.fullDelay = .milliseconds(20)
            controller.update(scrollView, text: text, fontSize: 14, topInset: 0, appearanceName: nil,
                              reveal: SourceLineReveal(line: 0, token: 0))
        }

        var spans: [TypstMatchSpan] { (textView as! TypstSourceTextView).matchSpans }

        func background(at location: Int) -> NSColor? {
            spans.first { NSLocationInRange(location, $0.range) }
                .map { $0.isCurrent ? TypstSourceEditorController.findCurrentColor : TypstSourceEditorController.findMatchColor }
        }

        var highlighted: [Int] { (0..<(textView.string as NSString).length).filter { background(at: $0) != nil } }
    }

    func testMatchesAreHighlightedAndTheFocusedOneStandsOut() {
        let rig = Rig(text: "ab ab ab\n")
        rig.driver.setQuery("ab"); rig.driver.runSearch()
        XCTAssertEqual(rig.highlighted, [0, 1, 3, 4, 6, 7])
        XCTAssertEqual(rig.background(at: 0), TypstSourceEditorController.findCurrentColor)
        XCTAssertEqual(rig.background(at: 3), TypstSourceEditorController.findMatchColor)
        rig.driver.next()
        XCTAssertEqual(rig.background(at: 0), TypstSourceEditorController.findMatchColor)
        XCTAssertEqual(rig.background(at: 3), TypstSourceEditorController.findCurrentColor)
    }

    func testANewSearchReplacesTheOldHighlights() {
        let rig = Rig(text: "ab cd\n")
        rig.driver.setQuery("ab"); rig.driver.runSearch()
        XCTAssertEqual(rig.highlighted, [0, 1])
        rig.driver.setQuery("cd"); rig.driver.runSearch()
        XCTAssertEqual(rig.highlighted, [3, 4], "the first search's highlights are gone")
    }

    func testClearingRemovesTheHighlights() {
        let rig = Rig(text: "ab ab\n")
        rig.driver.setQuery("ab"); rig.driver.runSearch()
        rig.driver.clear()
        XCTAssertEqual(rig.highlighted, [])
    }

    func testShowingMatchesNeverTouchesTheBufferTheSelectionOrTheUndoStack() {
        let rig = Rig(text: "ab ab\n")
        rig.textView.setSelectedRange(NSRange(location: 1, length: 3))
        rig.driver.setQuery("ab"); rig.driver.runSearch(); rig.driver.next()
        XCTAssertEqual(rig.textView.selectedRange(), NSRange(location: 1, length: 3))
        XCTAssertEqual(rig.buffer.text, "ab ab\n")
        XCTAssertFalse(rig.buffer.isDirty)
        XCTAssertFalse(rig.buffer.undo.manager.canUndo)
    }

    func testATypedCharacterNextToAMatchIsNotHighlighted() {
        let rig = Rig(text: "ab cd\n")
        rig.driver.setQuery("ab"); rig.driver.runSearch()
        rig.textView.insertText("Z", replacementRange: NSRange(location: 2, length: 0))
        XCTAssertFalse(rig.highlighted.contains(2))
        XCTAssertEqual(rig.highlighted, [0, 1])
    }

    func testReplaceAllReachesTheBufferAndIsOneUndoStep() {
        let rig = Rig(text: "cat dog cat\n")
        rig.driver.setQuery("cat"); rig.driver.runSearch()
        rig.driver.setReplacement("bird")
        XCTAssertEqual(rig.driver.replaceAll(), 2)
        XCTAssertEqual(rig.buffer.text, "bird dog bird\n")
        XCTAssertTrue(rig.buffer.isDirty)
        XCTAssertEqual(rig.buffer.undo.manager.undoActionName, "Replace All")
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.textView.string, "cat dog cat\n", "one undo brings every match back")
        XCTAssertEqual(rig.buffer.text, "cat dog cat\n")
        rig.buffer.undo.manager.redo()
        XCTAssertEqual(rig.textView.string, "bird dog bird\n")
    }

    func testReplaceCurrentIsOneUndoStepEach() {
        let rig = Rig(text: "cat cat\n")
        rig.driver.setQuery("cat"); rig.driver.runSearch()
        rig.driver.setReplacement("x")
        XCTAssertTrue(rig.driver.replaceCurrent())
        XCTAssertEqual(rig.buffer.text, "x cat\n")
        XCTAssertEqual(rig.buffer.undo.manager.undoActionName, "Replace")
        rig.buffer.undo.manager.undo()
        XCTAssertEqual(rig.buffer.text, "cat cat\n")
    }

    func testReplacingAroundEmojiKeepsTheTextIntact() {
        let rig = Rig(text: "😀 cat 😀 cat\n")
        rig.driver.setQuery("cat"); rig.driver.runSearch()
        rig.driver.setReplacement("🐱")
        XCTAssertEqual(rig.driver.replaceAll(), 2)
        XCTAssertEqual(rig.buffer.text, "😀 🐱 😀 🐱\n")
    }

    func testMatchesFollowTheTextAsItIsEdited() async throws {
        let rig = Rig(text: "ab\nab\n")
        rig.driver.setQuery("ab"); rig.driver.runSearch()
        rig.textView.insertText("ab ", replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(rig.driver.resultCount, 3)
        XCTAssertEqual(rig.highlighted, [0, 1, 3, 4, 6, 7])
    }

    func testReplacingKeepsTheSyntaxColors() async {
        let rig = Rig(text: "#let cat = 1\n")
        await rig.controller.highlighter.waitUntilIdle()
        rig.driver.setQuery("cat"); rig.driver.runSearch()
        rig.driver.setReplacement("dog")
        _ = rig.driver.replaceAll()
        await rig.controller.highlighter.waitUntilIdle()
        let color = rig.textView.renderingAttribute(.foregroundColor, at: 1) as? NSColor
        XCTAssertNotNil(color)
        XCTAssertNotEqual(color, .labelColor, "the keyword is still colored")
    }

    func testMatchesAreDrawnBehindTheText() throws {
        let rig = Rig(text: "match here and here\nplain line\n")
        rig.scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 100)
        rig.textView.frame = NSRect(x: 0, y: 0, width: 500, height: 100)
        func snapshot() throws -> NSBitmapImageRep {
            let rep = try XCTUnwrap(rig.textView.bitmapImageRepForCachingDisplay(in: rig.textView.bounds))
            rig.textView.cacheDisplay(in: rig.textView.bounds, to: rep)
            return rep
        }
        let before = try snapshot()
        rig.driver.setQuery("here"); rig.driver.runSearch()
        let after = try snapshot()
        var different = 0
        for y in stride(from: 0, to: before.pixelsHigh, by: 2) { for x in stride(from: 0, to: before.pixelsWide, by: 2) {
            if before.colorAt(x: x, y: y) != after.colorAt(x: x, y: y) { different += 1 }
        } }
        XCTAssertGreaterThan(different, 40, "the matches' background shows")
        rig.driver.clear()
        let cleared = try snapshot()
        var left = 0
        for y in stride(from: 0, to: before.pixelsHigh, by: 2) { for x in stride(from: 0, to: before.pixelsWide, by: 2) {
            if before.colorAt(x: x, y: y) != cleared.colorAt(x: x, y: y) { left += 1 }
        } }
        XCTAssertEqual(left, 0, "and goes when Find is cleared")
    }

    func testMatchesFollowATypedCharacterAndDoNotCoverIt() {
        let rig = Rig(text: "ab cd ab\n")
        rig.driver.setQuery("ab"); rig.driver.runSearch()
        rig.textView.insertText("ZZ", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(rig.spans.map(\.range), [NSRange(location: 2, length: 2), NSRange(location: 8, length: 2)])
    }
}
