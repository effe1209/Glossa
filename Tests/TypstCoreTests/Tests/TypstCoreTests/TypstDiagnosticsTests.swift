import Foundation
import Testing
@testable import TypstCore
@testable import TypstServices

private func diag(
    _ severity: TypstDiagnostic.Severity,
    _ message: String,
    file: String? = nil,
    start: Int = 0,
    end: Int = 0,
    package: String? = nil
) -> TypstDiagnostic {
    TypstDiagnostic(
        severity: severity,
        message: message,
        location: file.map { TypstLocation(file: $0, package: package, start: start, end: end) },
        hints: [],
        trace: []
    )
}

private func diag(_ message: String, file: String? = nil, start: Int = 0, end: Int = 0, package: String? = nil) -> TypstDiagnostic {
    diag(.error, message, file: file, start: start, end: end, package: package)
}

/// A project folder with a cache folder for packages and a file outside it, removed afterwards.
private final class Sandbox {
    let base: URL, root: URL, cache: URL

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-typstcore-diag-\(UUID().uuidString)")
        root = base.appendingPathComponent("root")
        cache = base.appendingPathComponent("cache")
        let outside = base.appendingPathComponent("outside")
        for folder in [root, cache, outside] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try "secret".write(to: outside.appendingPathComponent("s.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link.txt"), withDestinationURL: outside.appendingPathComponent("s.txt"))
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func write(_ path: String, _ text: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Compiles `text` as main.typ, offline, with an empty package cache.
    func compile(_ text: String) throws -> TypstCompileOutput {
        try write("main.typ", text)
        let engine = try TypstEngine(config: .init(packageCacheDirectory: cache, localPackagesDirectory: cache, allowsNetwork: false))
        return try engine.makeWorld(root: root, main: "main.typ").compile(generation: 1)
    }
}

// MARK: - Classification

@Suite("TypstDiagnosticKind")
struct TypstDiagnosticKindTests {
    /// Every case, from what Typst really says.
    @Test(arguments: [
        ("#image(\"nope.png\")", "missingFile"),
        ("#include \"nope.typ\"", "missingFile"),
        ("#read(\"link.txt\")", "accessDenied"),
        ("#import \"@preview/zebraw:0.5.0\": *", "packageOffline"),
        ("#import \"@local/nothere:1.0.0\": *", "packageNotFound"),
        ("#set text(font: \"NoSuchFam\")\nx", "unknownFont"),
    ])
    func realCompilationsAreClassified(source: String, expected: String) throws {
        let output = try Sandbox().compile(source)
        let found = try #require(output.diagnostics.first)
        switch (found.kind, expected) {
        case (.missingFile(let path?), "missingFile"): #expect(path.hasSuffix("nope.png") || path.hasSuffix("nope.typ"))
        case (.accessDenied, "accessDenied"): break
        case (.packageOffline, "packageOffline"): break
        case (.packageNotFound(let spec), "packageNotFound"): #expect(spec == "@local/nothere:1.0.0")
        case (.unknownFont(let family), "unknownFont"): #expect(family == "nosuchfam")
        default: Issue.record("\(found.message) was classified as \(found.kind), expected \(expected)")
        }
    }

    @Test(arguments: [
        ("file not found (searched at /a/b.png)", TypstDiagnosticKind.missingFile(searchedAt: "/a/b.png")),
        ("file not found", .missingFile(searchedAt: nil)),
        ("failed to load file (access denied)", .accessDenied),
        ("failed to download package (offline mode: the package is not in the cache and downloads are off)", .packageOffline),
        ("failed to download package (timed out)", .packageDownloadFailed(reason: "timed out")),
        ("failed to download package", .packageDownloadFailed(reason: nil)),
        ("package not found (searched for @preview/x:1.0.0)", .packageNotFound(spec: "@preview/x:1.0.0")),
        ("package not found", .packageNotFound(spec: nil)),
        ("unknown font family: libertinus serif", .unknownFont(family: "libertinus serif")),
        ("unknown font family: ", .other),
        ("cannot add integer and string", .other),
        ("", .other),
    ])
    func messagesMapToKinds(message: String, expected: TypstDiagnosticKind) {
        #expect(TypstDiagnosticKind(message: message) == expected)
    }

    @Test func aDocumentSayingTheSameWordsIsNotTakenForAProblem() throws {
        let output = try Sandbox().compile("#panic(\"file not found (searched at /x)\")")
        let found = try #require(output.diagnostics.first)
        #expect(found.message.contains("file not found"))
        #expect(found.kind == .other)
    }

    @Test func aProblemInsideAPackageIsNeverActionable() {
        let inside = diag("file not found (searched at /p/x.png)", file: "lib.typ", package: "@preview/x:1.0.0")
        #expect(inside.kind == .other)
        #expect(diag("file not found (searched at /p/x.png)", file: "a.typ").kind == .missingFile(searchedAt: "/p/x.png"))
        #expect(diag("file not found (searched at /p/x.png)").kind == .missingFile(searchedAt: "/p/x.png")) // no place at all
    }

    @Test func quickActions() {
        #expect(TypstDiagnosticKind.missingFile(searchedAt: nil).quickActions == [.locateFile])
        #expect(TypstDiagnosticKind.accessDenied.quickActions == [.locateFile, .allowFolderAccess])
        #expect(TypstDiagnosticKind.packageOffline.quickActions == [.retry])
        #expect(TypstDiagnosticKind.packageNotFound(spec: nil).quickActions == [.retry])
        #expect(TypstDiagnosticKind.packageDownloadFailed(reason: nil).quickActions == [.retry])
        #expect(TypstDiagnosticKind.unknownFont(family: "x").quickActions == [.openFontSettings])
        #expect(TypstDiagnosticKind.other.quickActions.isEmpty)
    }
}

// MARK: - The store

@MainActor
@Suite("TypstDiagnosticsStore")
struct TypstDiagnosticsStoreTests {
    private func store(_ texts: [String: String] = [:]) -> TypstDiagnosticsStore {
        TypstDiagnosticsStore { texts[$0] }
    }

    @Test func rangesAndColumnsAreInTheEditorsUnits() throws {
        // "😀 x": the emoji is 4 bytes and 2 UTF-16 units; x is at byte 5, UTF-16 offset 3.
        let text = "😀 x\nsecond"
        let store = store(["a.typ": text])
        store.update(diagnostics: [diag("boom", file: "a.typ", start: 5, end: 6)], generation: 1)

        let item = try #require(store.items.first)
        #expect(item.file == "a.typ")
        #expect(item.utf16Range == 3..<4)
        #expect(item.line == 1)
        #expect(item.utf16Column == 4)
        #expect(item.scalarColumn == 3)
        #expect((text as NSString).substring(with: NSRange(item.utf16Range!)) == "x")

        store.update(diagnostics: [diag("on line two", file: "a.typ", start: 7, end: 13)], generation: 2)
        let second = try #require(store.items.first)
        #expect(second.line == 2)
        #expect(second.utf16Column == 1)
        #expect((text as NSString).substring(with: NSRange(second.utf16Range!)) == "second")
    }

    @Test func groupsByFileCountsAndOrdersErrorsFirst() {
        let store = store(["a.typ": "0123456789", "b.typ": "0123456789"])
        store.update(diagnostics: [
            diag(.warning, "w-b", file: "b.typ", start: 1, end: 2),
            diag(.error, "e-b-late", file: "b.typ", start: 7, end: 8),
            diag(.error, "e-a", file: "a.typ", start: 3, end: 4),
            diag(.error, "e-nowhere"),
            diag(.error, "e-b-early", file: "b.typ", start: 2, end: 3),
            diag(.warning, "w-a", file: "a.typ", start: 0, end: 1),
        ], generation: 1)

        #expect(store.errorCount == 4)
        #expect(store.warningCount == 2)
        #expect(store.items.map(\.message) == ["e-a", "e-b-early", "e-b-late", "e-nowhere", "w-a", "w-b"])
        #expect(store.items.map(\.id) == [0, 1, 2, 3, 4, 5])
        #expect(Set(store.byFile.keys) == ["a.typ", "b.typ"])
        #expect(store.byFile["b.typ"]?.map(\.message) == ["e-b-early", "e-b-late", "w-b"])
    }

    @Test func byFileIsInPositionOrderWithinAFile() {
        let store = store(["a.typ": "0123456789"])
        store.update(diagnostics: [
            diag(.error, "late", file: "a.typ", start: 8, end: 9),
            diag(.warning, "mid", file: "a.typ", start: 4, end: 5),
            diag(.error, "early", file: "a.typ", start: 1, end: 2),
        ], generation: 1)
        #expect(store.byFile["a.typ"]?.map(\.message) == ["early", "late", "mid"])
    }

    @Test func packageAndPlacelessProblemsAreListedButNotGroupedByFile() throws {
        let store = store(["a.typ": "x"])
        store.update(diagnostics: [
            diag("inside a package", file: "lib.typ", start: 0, end: 1, package: "@preview/x:1.0.0"),
            diag("nowhere"),
        ], generation: 1)
        #expect(store.items.count == 2)
        #expect(store.byFile.isEmpty)
        #expect(store.items.allSatisfy { $0.file == nil && $0.utf16Range == nil && $0.line == nil })
    }

    @Test func aFileWithoutTextStillListsItsProblems() throws {
        let store = store()
        store.update(diagnostics: [diag("boom", file: "gone.typ", start: 3, end: 4)], generation: 1)
        let item = try #require(store.items.first)
        #expect(item.file == "gone.typ")
        #expect(item.utf16Range == nil)
        #expect(item.line == nil)
        #expect(store.byFile["gone.typ"]?.count == 1)
    }

    @Test func aRangePastTheEndIsClampedNotLost() throws {
        let store = store(["a.typ": "abc"])
        store.update(diagnostics: [diag("boom", file: "a.typ", start: 2, end: 99)], generation: 1)
        #expect(store.items.first?.utf16Range == 2..<3)
    }

    // MARK: Generations

    @Test func anOlderResultIsIgnoredAndANewerOneReplaces() {
        let store = store()
        store.update(diagnostics: [diag("new")], generation: 5)
        store.update(diagnostics: [diag("old one"), diag("old two")], generation: 4)
        #expect(store.generation == 5)
        #expect(store.items.map(\.message) == ["new"])

        store.update(diagnostics: [diag("same generation")], generation: 5)
        #expect(store.items.map(\.message) == ["same generation"])
        store.update(diagnostics: [], generation: 6)
        #expect(store.items.isEmpty)
        #expect(store.errorCount == 0 && store.warningCount == 0)
    }

    @Test func clearForgetsEverythingAndAcceptsAnyGenerationAfter() {
        let store = store()
        store.update(diagnostics: [diag("a")], generation: 9)
        store.select(.next)
        store.clear()
        #expect(store.items.isEmpty && store.byFile.isEmpty && store.selectedID == nil && store.generation == 0)
        store.update(diagnostics: [diag("b")], generation: 1)
        #expect(store.items.map(\.message) == ["b"])
    }

    // MARK: Selection

    @Test func selectionStepsThroughAndWraps() {
        let store = store()
        store.update(diagnostics: [diag("one"), diag("two"), diag("three")], generation: 1)

        #expect(store.select(.next)?.message == "one")
        #expect(store.select(.next)?.message == "two")
        #expect(store.select(.next)?.message == "three")
        #expect(store.select(.next)?.message == "one") // wraps
        #expect(store.select(.previous)?.message == "three") // wraps back
        #expect(store.select(.previous)?.message == "two")

        store.select(id: nil)
        #expect(store.select(.previous)?.message == "three") // none selected: previous is the last
        store.select(id: nil)
        #expect(store.select(.next)?.message == "one") // none selected: next is the first
    }

    @Test func selectingWithNothingToSelect() {
        let store = store()
        #expect(store.select(.next) == nil)
        #expect(store.select(.previous) == nil)
        #expect(store.selectedID == nil)
        store.update(diagnostics: [diag("one")], generation: 1)
        store.select(id: 7) // no such diagnostic: ignored
        #expect(store.selectedID == nil)
        store.select(id: 0)
        #expect(store.selected?.message == "one")
    }

    @Test func theSelectionSurvivesAnUpdateThatStillHasIt() {
        let store = store()
        store.update(diagnostics: [diag("first"), diag("second")], generation: 1)
        store.select(id: 1)
        store.update(diagnostics: [diag("zero"), diag("first"), diag("second")], generation: 2)
        #expect(store.selected?.message == "second") // same diagnostic, new position
        #expect(store.selectedID == 2)

        store.update(diagnostics: [diag("first")], generation: 3)
        #expect(store.selected == nil) // it was fixed
    }

    // MARK: With a real compilation

    @Test func theRealPathFromCompileOutputToSelectedText() throws {
        let sandbox = try Sandbox()
        try sandbox.write("chapter.typ", "héllo 😀 #(1 + \"a\")\n")
        let main = "#set text(font: \"NoSuchFam\")\n#include \"chapter.typ\"\n"
        try sandbox.write("main.typ", main)
        let engine = try TypstEngine()
        let output = try engine.makeWorld(root: sandbox.root, main: "main.typ").compile(generation: 3)

        let texts = ["main.typ": main, "chapter.typ": try String(contentsOf: sandbox.root.appendingPathComponent("chapter.typ"), encoding: .utf8)]
        let store = TypstDiagnosticsStore { texts[$0] }
        store.update(with: output)

        #expect(store.generation == 3)
        #expect(store.errorCount == 1)
        #expect(store.warningCount == 1)
        let error = try #require(store.byFile["chapter.typ"]?.first)
        #expect(error.severity == .error)
        #expect(error.message == "cannot add integer and string")
        let range = try #require(error.utf16Range)
        #expect((texts["chapter.typ"]! as NSString).substring(with: NSRange(range)) == "1 + \"a\"")
        #expect(error.line == 1)
        let warning = try #require(store.byFile["main.typ"]?.first)
        #expect(warning.kind == .unknownFont(family: "nosuchfam"))
        #expect(warning.line == 1)
        // The error comes first, so "next" goes to it.
        #expect(store.select(.next)?.file == "chapter.typ")
    }
}
