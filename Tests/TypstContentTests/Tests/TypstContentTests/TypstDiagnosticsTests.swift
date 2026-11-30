import XCTest
@testable import TypstContent
@testable import TypstCore

private func diag(_ message: String, start: Int = 0, end: Int = 0, file: String? = "main.typ") -> TypstDiagnostic {
    diag(.error, message, start: start, end: end, file: file)
}

private func diag(_ severity: TypstDiagnostic.Severity, _ message: String,
                  start: Int = 0, end: Int = 0, file: String? = "main.typ") -> TypstDiagnostic {
    TypstDiagnostic(
        severity: severity, message: message,
        location: file.map { TypstLocation(file: $0, package: nil, start: start, end: end) },
        hints: [], trace: []
    )
}

/// The diagnostics a Typst tab holds, read against its buffer, and what choosing one does.
@MainActor
final class TypstContentDiagnosticsTests: XCTestCase {
    func testAContentStartsWithNoDiagnostics() {
        let content = TypstContent()
        XCTAssertEqual(content.diagnostics.generation, 0)
        XCTAssertTrue(content.diagnostics.items.isEmpty)
    }

    // MARK: What the source underlines

    func testTheSourceUnderlinesOnlyTheProblemsInItsOwnFile() {
        let content = TypstContent()
        content.buffer.replaceText("é = Title\n#bad\n")
        content.diagnostics.update(diagnostics: [
            diag(.error, "own error", start: 11, end: 15, file: "untitled.typ"),
            diag(.warning, "own warning", start: 0, end: 2, file: "untitled.typ"),
            diag(.error, "another file", start: 0, end: 3, file: "other.typ"),
            diag(.error, "no place", file: nil),
        ], generation: 7)
        let set = content.underlineSet
        XCTAssertEqual(set.generation, 7)
        // Errors first, in UTF-16 units: the é is one unit, so "#bad" starts at 10.
        XCTAssertEqual(set.marks, [TypstDiagnosticMark(range: 10..<14, isError: true),
                                   TypstDiagnosticMark(range: 0..<1, isError: false)])
    }

    func testASavedFileNamesItsOwnMainFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("underline-\(UUID().uuidString).typ")
        try "#bad\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let content = try TypstContent(contentsOf: url)
        content.diagnostics.update(diagnostics: [
            diag(.error, "mine", start: 0, end: 4, file: url.lastPathComponent),
            diag(.error, "untitled's", start: 0, end: 4, file: "untitled.typ"),
        ], generation: 1)
        XCTAssertEqual(content.underlineSet.marks, [TypstDiagnosticMark(range: 0..<4, isError: true)])
    }

    func testNoProblemsMeansNoMarks() {
        XCTAssertEqual(TypstContent().underlineSet, TypstUnderlineSet.empty)
    }

    func testRangesAreReadAgainstTheBuffersText() {
        let content = TypstContent()
        content.buffer.replaceText("é = Title\n#bad\n")
        // The first line is 11 UTF-8 bytes (é takes two) but 10 UTF-16 units, so "#bad" starts at byte 11.
        content.diagnostics.update(diagnostics: [diag("unknown variable: bad", start: 11, end: 15)], generation: 1)
        let item = content.diagnostics.items[0]
        XCTAssertEqual(item.utf16Range, 10..<14)
        XCTAssertEqual(item.line, 2)
        XCTAssertEqual(item.scalarColumn, 1)
    }

    func testTheTextIsTheBuffersCurrentTextWhenAResultArrives() {
        let content = TypstContent()
        content.buffer.replaceText("abc\n")
        content.buffer.replaceText("abc\ndef\n")
        content.diagnostics.update(diagnostics: [diag("x", start: 4, end: 7)], generation: 1)
        XCTAssertEqual(content.diagnostics.items[0].utf16Range, 4..<7)
        XCTAssertEqual(content.diagnostics.items[0].line, 2)
    }

    func testTwoContentsKeepTheirOwnDiagnostics() {
        let a = TypstContent(), b = TypstContent()
        a.diagnostics.update(diagnostics: [diag("only a")], generation: 1)
        XCTAssertEqual(a.diagnostics.items.count, 1)
        XCTAssertTrue(b.diagnostics.items.isEmpty)
    }
}

@MainActor
final class TypstDiagnosticNavigatorTests: XCTestCase {
    private func rig() -> (store: TypstDiagnosticsStore, navigator: TypstDiagnosticNavigator, chosen: () -> [Int]) {
        let store = TypstDiagnosticsStore { _ in "0123456789\n0123456789\n0123456789\n" }
        store.update(diagnostics: [
            diag(.error, "first", start: 0, end: 3),
            diag(.error, "second", start: 12, end: 15),
            diag(.warning, "third", start: 24, end: 27),
        ], generation: 1)
        var log: [Int] = []
        let navigator = TypstDiagnosticNavigator(store: store) { log.append($0.id) }
        return (store, navigator, { log })
    }

    func testChoosingADiagnosticSelectsItAndAsksForItsRange() {
        var requested: [Range<Int>?] = []
        let store = TypstDiagnosticsStore { _ in "0123456789\n0123456789\n" }
        store.update(diagnostics: [diag("a", start: 0, end: 3), diag("b", start: 12, end: 15)], generation: 1)
        let navigator = TypstDiagnosticNavigator(store: store) { requested.append($0.utf16Range) }
        navigator.choose(store.items[1])
        XCTAssertEqual(store.selectedID, 1)
        XCTAssertEqual(requested, [12..<15])
    }

    func testSteppingGoesThroughThemAndWraps() {
        let (store, navigator, chosen) = rig()
        navigator.step(.next); navigator.step(.next); navigator.step(.next); navigator.step(.next)
        XCTAssertEqual(chosen(), [0, 1, 2, 0])
        XCTAssertEqual(store.selectedID, 0)
        navigator.step(.previous)
        XCTAssertEqual(chosen().last, 2)
    }

    func testSteppingWithNoDiagnosticsAsksForNothing() {
        let store = TypstDiagnosticsStore { _ in "" }
        store.update(diagnostics: [], generation: 1)
        var calls = 0
        let navigator = TypstDiagnosticNavigator(store: store) { _ in calls += 1 }
        navigator.step(.next); navigator.step(.previous)
        XCTAssertEqual(calls, 0)
        XCTAssertNil(store.selectedID)
    }

    func testPreviousFromNothingPicksTheLast() {
        let (_, navigator, chosen) = rig()
        navigator.step(.previous)
        XCTAssertEqual(chosen(), [2])
    }
}
