import Foundation
import PDFKit
import XCTest
@testable import TypstContent
@testable import TypstCore

private func pdfData() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 100, height: 100)
    let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
    context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
    return data as Data
}

private func diagnostic(_ severity: TypstDiagnostic.Severity, _ message: String) -> TypstDiagnostic {
    TypstDiagnostic(severity: severity, message: message, location: nil, hints: [], trace: [])
}

/// A compiler that records what it is given and answers with what the test says.
private final class FakeCompiler: TypstCompiling, @unchecked Sendable {
    private let lock = NSLock()
    private var _overlays: [(path: String, text: String)] = []
    private var _compiles = 0
    var delay: TimeInterval = 0
    var pdf: Data? = pdfData()
    var diagnostics: [TypstDiagnostic] = []
    private var _jumps: [(page: Int, x: Double, y: Double)] = []
    private var _jumpAnswer: TypstJump?
    var jumpAnswer: TypstJump? {
        get { lock.withLock { _jumpAnswer } }
        set { lock.withLock { _jumpAnswer = newValue } }
    }
    var jumps: [(page: Int, x: Double, y: Double)] { lock.withLock { _jumps } }
    private var _exports: [TypstPDFStandard] = []
    var exports: [TypstPDFStandard] { lock.withLock { _exports } }
    func exportPDF(standard: TypstPDFStandard) throws -> TypstCompileOutput {
        lock.withLock { _exports.append(standard) }
        return TypstCompileOutput(generation: 0, pdf: Data("%PDF-1.7 exported as \(standard.title)".utf8), pageCount: 1, diagnostics: [], duration: .zero)
    }
    private var _targets: [Int: (page: Int, x: Double, y: Double)] = [:]
    private var _targetQueries: [Int] = []
    /// What the compiler says about the text at a byte offset; nothing for any other.
    func answerTarget(atByte byte: Int, _ target: (page: Int, x: Double, y: Double)) { lock.withLock { _targets[byte] = target } }
    var targetQueries: [Int] { lock.withLock { _targetQueries } }

    var overlays: [(path: String, text: String)] { lock.withLock { _overlays } }
    var compiles: Int { lock.withLock { _compiles } }
    var lastText: String? { overlays.last?.text }

    func setMain(_ path: String) throws {}
    func setOverlay(path: String, text: String) throws { lock.withLock { _overlays.append((path, text)) } }
    func removeOverlay(path: String) throws {}
    private var _invalidated: [String] = []
    var invalidated: [String] { lock.withLock { _invalidated } }
    func invalidate(path: String) throws { lock.withLock { _invalidated.append(path) } }
    func previewTarget(file: String, byteOffset: Int) throws -> (page: Int, x: Double, y: Double)? {
        lock.withLock { _targetQueries.append(byteOffset); return _targets[byteOffset] }
    }
    func jump(fromClickOnPage page: Int, x: Double, y: Double) throws -> TypstJump? {
        lock.withLock { _jumps.append((page, x, y)); return _jumpAnswer }
    }
    func compile(generation: UInt64) throws -> TypstCompileOutput {
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        lock.withLock { _compiles += 1 }
        return TypstCompileOutput(generation: generation, pdf: pdf, pageCount: pdf == nil ? 0 : 1,
                                  diagnostics: diagnostics, duration: .zero)
    }
}

/// Records the projects the driver asked a compiler for.
private final class Factory: @unchecked Sendable {
    private let lock = NSLock()
    private var _locations: [TypstProjectLocation] = []
    private var _failures: Int
    let compiler = FakeCompiler()
    init(failingFirst failures: Int = 0) { _failures = failures }
    var locations: [TypstProjectLocation] { lock.withLock { _locations } }

    var make: TypstCompilationDriver.CompilerFactory {
        { [self] location in
            let shouldFail: Bool = lock.withLock {
                _locations.append(location)
                if _failures > 0 { _failures -= 1; return true }
                return false
            }
            if shouldFail { throw TypstError.invalidArgument("no compiler today") }
            return compiler
        }
    }
}

private struct Sandbox {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-typstcomp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func file(_ name: String, _ text: String) throws -> URL {
        let target = url.appendingPathComponent(name)
        try Data(text.utf8).write(to: target)
        return target
    }
    func remove() { try? FileManager.default.removeItem(at: url) }
}

@MainActor
private func waitUntil(timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

@MainActor
private func eventually(timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
                        _ condition: () -> Bool) async {
    let reached = await waitUntil(timeout: timeout, condition)
    XCTAssertTrue(reached, "timed out waiting", file: file, line: line)
}

/// A debounce long enough that only an immediate request compiles within a test.
private let slowDebounce = TypstCompileServiceConfig(debounce: .seconds(60))
private let fastDebounce = TypstCompileServiceConfig(debounce: .milliseconds(40))

@MainActor
final class TypstCompilationDriverTests: XCTestCase {
    private var box: Sandbox!

    override func setUpWithError() throws { box = try Sandbox() }
    override func tearDown() async throws { box.remove() }

    private func content(_ text: String = "= Hi\n", name: String = "doc.typ", factory: Factory,
                         config: TypstCompileServiceConfig = slowDebounce) throws -> TypstContent {
        let url = try box.file(name, text)
        return TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: config)
    }

    func testNothingStartsUntilTheTabAsksForIt() async throws {
        let factory = Factory()
        let content = try content(factory: factory)
        content.buffer.replaceText("= Changed\n")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(factory.locations.isEmpty)
        XCTAssertFalse(content.compilation!.hasStarted)
    }

    func testBeginningStartsTheCompilerOnTheFilesFolderAndCompilesTheCurrentText() async throws {
        let factory = Factory()
        let content = try content("= Hi\n", factory: factory)
        content.buffer.replaceText("= Typed first\n")
        content.beginCompiling()
        content.beginCompiling()   // once
        let done = await waitUntil { factory.compiler.compiles >= 1 && !content.isCompiling }
        XCTAssertTrue(done)
        XCTAssertEqual(factory.locations, [TypstProjectLocation(root: box.url, main: "doc.typ")])
        XCTAssertEqual(factory.compiler.overlays.first?.text, "= Typed first\n")
        XCTAssertEqual(factory.compiler.overlays.first?.path, "doc.typ")
        XCTAssertEqual(factory.compiler.compiles, 1)
        content.cleanup()
    }

    func testAResultReachesThePreviewAndTheStatus() async throws {
        let factory = Factory()
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually { content.status == .upToDate }
        XCTAssertEqual(content.preview.pageCount, 1)
        content.cleanup()
    }

    func testAFailedDocumentShowsItsDiagnosticsAndKeepsTheLastPreview() async throws {
        let factory = Factory()
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually { content.status == .upToDate }

        factory.compiler.pdf = nil
        factory.compiler.diagnostics = [diagnostic(.error, "boom"), diagnostic(.warning, "hmm")]
        content.compileNow()
        await eventually { content.status == .failed(errorCount: 1) }
        XCTAssertEqual(content.diagnostics.errorCount, 1)
        XCTAssertEqual(content.diagnostics.warningCount, 1)
        XCTAssertEqual(content.preview.pageCount, 1, "the last valid preview stays")
        XCTAssertEqual(content.preview.state, .outdated(errorCount: 1))
        content.cleanup()
    }

    func testIsCompilingIsTrueWhileItRuns() async throws {
        let factory = Factory()
        factory.compiler.delay = 0.4
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually(timeout: 5) { content.isCompiling }
        XCTAssertEqual(content.status, .compiling)
        await eventually { !content.isCompiling && content.status == .upToDate }
        content.cleanup()
    }

    // MARK: Text and requests

    func testAnEditReachesTheCompilerButWaitsForTheDebounce() async throws {
        let factory = Factory()
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles == 1 }
        content.buffer.replaceText("= One\n")
        content.buffer.replaceText("= Two\n")
        await eventually { factory.compiler.lastText == "= Two\n" }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(factory.compiler.compiles, 1, "an edit alone is held back by the debounce")
        content.cleanup()
    }

    func testEditsCompileAfterTheDebounce() async throws {
        let factory = Factory()
        let content = try content(factory: factory, config: fastDebounce)
        content.beginCompiling()
        await eventually { factory.compiler.compiles == 1 }
        content.buffer.replaceText("= Edited\n")
        await eventually { factory.compiler.compiles == 2 }
        XCTAssertEqual(factory.compiler.lastText, "= Edited\n")
        content.cleanup()
    }

    func testCompileNowUsesTheTextTypedJustBefore() async throws {
        let factory = Factory()
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles == 1 }
        content.buffer.replaceText("= Fresh\n")
        content.compileNow()
        await eventually { factory.compiler.compiles == 2 }
        XCTAssertEqual(factory.compiler.lastText, "= Fresh\n")
        content.cleanup()
    }

    func testSavingCompilesAtOnce() async throws {
        let factory = Factory()
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles == 1 }
        content.buffer.replaceText("= Saved\n")
        XCTAssertTrue(content.saveSync())
        await eventually { factory.compiler.compiles == 2 }
        XCTAssertEqual(factory.compiler.lastText, "= Saved\n")
        content.cleanup()
    }

    func testSavingACleanFileCompilesNothing() async throws {
        let factory = Factory()
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles == 1 }
        XCTAssertTrue(content.saveSync())
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(factory.compiler.compiles, 1)
        content.cleanup()
    }

    func testSaveAsMovesTheProject() async throws {
        let factory = Factory()
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles == 1 }
        let other = try Sandbox(); defer { other.remove() }
        content.buffer.replaceText("= Moved\n")
        XCTAssertTrue(content.saveAsSync(to: other.url.appendingPathComponent("new.typ"), isSecurityScoped: false))
        await eventually { factory.locations.count == 2 && factory.compiler.compiles == 2 }
        XCTAssertEqual(factory.locations.last, TypstProjectLocation(root: other.url, main: "new.typ"))
        XCTAssertEqual(factory.compiler.overlays.last?.path, "new.typ")
        XCTAssertEqual(factory.compiler.overlays.last?.text, "= Moved\n")
        content.cleanup()
    }

    // MARK: Failing and stopping

    func testACompilerThatCannotBeMadeIsAFailureAndTheNextRequestRetries() async throws {
        let factory = Factory(failingFirst: 1)
        let content = try content(factory: factory)
        content.beginCompiling()
        await eventually { content.compilation?.failure != nil }
        XCTAssertEqual(content.status, .failed(errorCount: 0))
        XCTAssertEqual(content.preview.state, .failedWithoutPreview(errorCount: 0))
        XCTAssertFalse(content.isCompiling)

        content.compileNow()
        await eventually { content.status == .upToDate }
        XCTAssertNil(content.compilation?.failure)
        XCTAssertEqual(factory.locations.count, 2)
        content.cleanup()
    }

    func testCleanupStopsCompiling() async throws {
        let factory = Factory()
        let content = try content(factory: factory, config: fastDebounce)
        content.beginCompiling()
        await eventually { factory.compiler.compiles == 1 }
        content.cleanup()
        content.buffer.replaceText("= After\n")
        content.compileNow()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(factory.compiler.compiles, 1)
        XCTAssertFalse(content.isCompiling)
    }

    func testAnUntitledBufferCompilesInAScratchFolderThatCleanupRemoves() async throws {
        let factory = Factory()
        let content = TypstContent(makeCompiler: factory.make, compileConfig: slowDebounce)
        content.buffer.replaceText("= Draft\n")
        content.beginCompiling()
        await eventually { factory.compiler.compiles == 1 }
        let location = try XCTUnwrap(factory.locations.first)
        XCTAssertEqual(location.main, "untitled.typ")
        XCTAssertTrue(FileManager.default.fileExists(atPath: location.root.path))
        XCTAssertEqual(factory.compiler.overlays.first?.text, "= Draft\n")
        content.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.root.path))
    }
}

@MainActor
final class TypstHiddenMemoryTests: XCTestCase {
    func testReleasingEvictsTheCompilerCacheAndGivesBackThePreview() async throws {
        var evictions = 0
        let content = TypstContent(makeCompiler: Factory().make, compileConfig: slowDebounce, evictCompilerCache: { evictions += 1 })
        content.buffer.replaceText("= Kept\n")
        await content.preview.show(pdf: pdfData(), generation: 1)
        content.releaseHiddenMemory()
        XCTAssertEqual(evictions, 1)
        XCTAssertTrue(content.preview.isReleased)
        XCTAssertEqual(content.buffer.text, "= Kept\n", "the text stays")
        XCTAssertEqual(content.status, .upToDate, "the status is what the last compile said")
    }

    func testTheUndoHistoryStaysWhileHidden() async {
        let content = TypstContent(evictCompilerCache: {})
        content.buffer.undo.manager.registerUndo(withTarget: content.buffer) { _ in }
        content.releaseHiddenMemory()
        XCTAssertTrue(content.buffer.undo.manager.canUndo)
    }

    func testResumingRestoresThePreview() async throws {
        let content = TypstContent(evictCompilerCache: {})
        await content.preview.show(pdf: pdfData(), generation: 1)
        content.releaseHiddenMemory()
        content.resumeAfterHidden()
        await eventually { content.preview.document != nil }
        XCTAssertFalse(content.preview.isReleased)
    }
}

/// The real compiler end to end: the engine, the world, the service and the results.
@MainActor
final class TypstRealCompilerTests: XCTestCase {
    private var box: Sandbox!
    override func setUpWithError() throws { box = try Sandbox() }
    override func tearDown() async throws { box.remove() }

    func testAValidDocumentBecomesAPreview() async throws {
        let url = try box.file("main.typ", "= Hello\n\nA paragraph.\n")
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url))
        content.beginCompiling()
        await eventually(timeout: 60) { content.status == .upToDate }
        XCTAssertGreaterThanOrEqual(content.preview.pageCount, 1)
        XCTAssertEqual(content.diagnostics.errorCount, 0)
        content.cleanup()
    }

    func testAnErrorIsReportedWithItsLineAndTheNextFixClearsIt() async throws {
        let url = try box.file("main.typ", "= Hello\n")
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), compileConfig: fastDebounce)
        content.beginCompiling()
        await eventually(timeout: 60) { content.status == .upToDate }

        content.buffer.replaceText("= Hello\n#unknownthing\n")
        await eventually(timeout: 30) { content.diagnostics.errorCount >= 1 }
        XCTAssertEqual(content.diagnostics.items.first?.line, 2)
        XCTAssertEqual(content.preview.state, .outdated(errorCount: content.diagnostics.errorCount))

        content.buffer.replaceText("= Hello again\n")
        await eventually(timeout: 30) { content.status == .upToDate }
        content.cleanup()
    }

    func testAFileNextToTheMainOneIsRead() async throws {
        _ = try box.file("part.typ", "= From the part\n")
        let url = try box.file("main.typ", "#include \"part.typ\"\n")
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url))
        content.beginCompiling()
        await eventually(timeout: 60) { content.status == .upToDate }
        content.cleanup()
    }

    func testAnUntitledBufferCompiles() async throws {
        let content = TypstContent()
        content.buffer.replaceText("= Untitled\n")
        content.beginCompiling()
        await eventually(timeout: 60) { content.status == .upToDate }
        content.cleanup()
    }
}

// MARK: - Preview click to source (T5.1)

@MainActor
final class TypstSourceJumpFromPreviewTests: XCTestCase {
    private var box: Sandbox!

    override func setUpWithError() throws { box = try Sandbox() }
    override func tearDown() async throws { box.remove() }

    private func started(_ text: String, factory: Factory) async throws -> TypstContent {
        let url = try box.file("doc.typ", text)
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: slowDebounce)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 && !content.isCompiling }
        return content
    }

    private func jumped(_ content: TypstContent, from before: Int) async -> TypstSourceJumpRequest? {
        let moved = await waitUntil(timeout: 3) { content.sourceJump.token > before }
        return moved ? content.sourceJump : nil
    }

    func testAClickOnTheMainFileSelectsTheWordItCameFrom() async throws {
        let factory = Factory()
        factory.compiler.jumpAnswer = .source(file: "doc.typ", package: nil, byteOffset: 8)
        let content = try await started("= Hello world\n", factory: factory)
        content.preview.onSourceClick?(3, 70.5, 120.25)
        let request = await jumped(content, from: 0)
        XCTAssertEqual(request?.range, 8..<13, "byte 8 is the `w` of `world`: the word is selected")
        XCTAssertEqual(factory.compiler.jumps.first?.page, 3)
        XCTAssertEqual(factory.compiler.jumps.first?.x, 70.5)
        XCTAssertEqual(factory.compiler.jumps.first?.y, 120.25)
        content.cleanup()
    }

    func testByteOffsetsAreReadAsUTF16AfterEmojiAndAccents() async throws {
        let factory = Factory()
        // "é😀 target": é is 2 bytes, 😀 is 4, the space 1, so `target` begins at byte 7 and at UTF-16 unit 4.
        factory.compiler.jumpAnswer = .source(file: "doc.typ", package: nil, byteOffset: 7)
        let content = try await started("é😀 target\n", factory: factory)
        content.preview.onSourceClick?(1, 10, 10)
        let request = await jumped(content, from: 0)
        XCTAssertEqual(request?.range, 4..<10)
        content.cleanup()
    }

    func testAClickThatPointsElsewhereChangesNothing() async throws {
        let factory = Factory()
        let content = try await started("= Hi\n", factory: factory)
        for answer: TypstJump? in [nil, .source(file: "other.typ", package: nil, byteOffset: 2),
                                   .source(file: "doc.typ", package: "@preview/x:1.0.0", byteOffset: 2),
                                   .url("https://example.com"), .page(TypstPreviewPosition(page: 1, x: 0, y: 0))] {
            factory.compiler.jumpAnswer = answer
            content.preview.onSourceClick?(1, 5, 5)
            try await Task.sleep(nanoseconds: 120_000_000)
            XCTAssertEqual(content.sourceJump.token, 0, "\(String(describing: answer))")
        }
        XCTAssertEqual(factory.compiler.jumps.count, 5, "each click was asked")
        content.cleanup()
    }

    func testEachClickIsANewRequestEvenForTheSamePlace() async throws {
        let factory = Factory()
        factory.compiler.jumpAnswer = .source(file: "doc.typ", package: nil, byteOffset: 2)
        let content = try await started("= Hi\n", factory: factory)
        content.preview.onSourceClick?(1, 5, 5)
        _ = await jumped(content, from: 0)
        let first = content.sourceJump
        content.preview.onSourceClick?(1, 5, 5)
        let second = await jumped(content, from: first.token)
        XCTAssertEqual(second?.range, first.range)
        XCTAssertEqual(second?.token, first.token + 1)
        content.cleanup()
    }

    func testNothingHappensBeforeTheCompilerStarted() async throws {
        let factory = Factory()
        factory.compiler.jumpAnswer = .source(file: "doc.typ", package: nil, byteOffset: 2)
        let url = try box.file("doc.typ", "= Hi\n")
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: slowDebounce)
        content.preview.onSourceClick?(1, 5, 5)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(content.sourceJump.token, 0)
        XCTAssertTrue(factory.compiler.jumps.isEmpty)
    }
}

// MARK: - Source to preview (T5.2)

@MainActor
final class TypstShowInPreviewTests: XCTestCase {
    private var box: Sandbox!

    override func setUpWithError() throws { box = try Sandbox() }
    override func tearDown() async throws { box.remove() }

    private func started(_ text: String, factory: Factory) async throws -> TypstContent {
        let url = try box.file("doc.typ", text)
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: slowDebounce)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 && !content.isCompiling }
        return content
    }

    func testTheCursorsTextIsAskedAboutAndItsPlaceReturned() async throws {
        let factory = Factory()
        factory.compiler.answerTarget(atByte: 6, (3, 40, 120))
        let content = try await started("= Hello\n", factory: factory)
        let target = await content.compilation?.previewTarget(cursor: 6)
        XCTAssertEqual(target?.page, 3)
        XCTAssertEqual(target?.x, 40)
        XCTAssertEqual(target?.y, 120)
        XCTAssertEqual(factory.compiler.targetQueries, [6], "asked once: the first place had an answer")
        content.cleanup()
    }

    func testAQuietCursorTriesThePlacesAroundItNearestFirst() async throws {
        let factory = Factory()
        // "ab\n\n  cd\n": the cursor on the blank line (byte 3); text above at 0, text below at byte 6.
        factory.compiler.answerTarget(atByte: 6, (2, 10, 20))
        let content = try await started("ab\n\n  cd\n", factory: factory)
        let target = await content.compilation?.previewTarget(cursor: 3)
        XCTAssertEqual(target?.page, 2)
        XCTAssertEqual(factory.compiler.targetQueries, [3, 0, 6], "the cursor, the line above, the line below: the first with an answer wins")
        content.cleanup()
    }

    func testOffsetsAreBytesAfterEmojiAndAccents() async throws {
        let factory = Factory()
        // "é😀 ab": the cursor after the space is at UTF-16 unit 4 and at byte 7.
        factory.compiler.answerTarget(atByte: 7, (1, 5, 5))
        let content = try await started("é😀 ab\n", factory: factory)
        let target = await content.compilation?.previewTarget(cursor: 4)
        XCTAssertEqual(target?.page, 1)
        XCTAssertEqual(factory.compiler.targetQueries.first, 7)
        content.cleanup()
    }

    func testNothingFoundIsNil() async throws {
        let factory = Factory()
        let content = try await started("a\nb\n", factory: factory)
        let target = await content.compilation?.previewTarget(cursor: 2)
        XCTAssertNil(target)
        XCTAssertGreaterThan(factory.compiler.targetQueries.count, 1, "the neighbours were tried")
        content.cleanup()
    }

    func testAskingBeforeTheCompilerStartedAsksNothing() async throws {
        let factory = Factory()
        let url = try box.file("doc.typ", "a\n")
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: slowDebounce)
        let target = await content.compilation?.previewTarget(cursor: 0)
        XCTAssertNil(target)
        XCTAssertTrue(factory.compiler.targetQueries.isEmpty)
    }

    func testTheCommandCountsItsRequestsAndSaysWhenThereWasNoPlace() async throws {
        let factory = Factory()
        let content = try await started("a\n", factory: factory)
        XCTAssertEqual(content.previewRequests, 0)
        content.showInPreview()
        let missed = await waitUntil(timeout: 3) { content.previewMisses == 1 }
        XCTAssertTrue(missed, "no place: it is said")
        XCTAssertEqual(content.previewRequests, 1)

        factory.compiler.answerTarget(atByte: 0, (1, 5, 5))
        content.showInPreview()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(content.previewRequests, 2)
        XCTAssertEqual(content.previewMisses, 1, "a place was found: nothing to say")
        content.cleanup()
    }

    func testThereIsAPreviewToShowAPlaceInOnceADocumentHasCompiled() async throws {
        let factory = Factory()
        let url = try box.file("doc.typ", "a\n")
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: slowDebounce)
        XCTAssertFalse(content.canShowInPreview)
        content.beginCompiling()
        let shown = await waitUntil(timeout: 5) { content.canShowInPreview }
        XCTAssertTrue(shown)
        content.cleanup()
    }
}

// MARK: - Export on save (T5.5)

@MainActor
final class TypstExportOnSaveTests: XCTestCase {
    private var box: Sandbox!

    override func setUpWithError() throws { box = try Sandbox() }
    override func tearDown() async throws { box.remove() }

    private func started(_ text: String = "= Hi\n", name: String = "Report.typ", factory: Factory,
                         enabled: Bool = true, standard: TypstPDFStandard = .standard) async throws -> TypstContent {
        let url = try box.file(name, text)
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: slowDebounce)
        content.exportOnSavePolicy = { (enabled, standard) }
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 && !content.isCompiling }
        return content
    }

    private func pdf(_ name: String = "Report.pdf") -> String? {
        try? String(contentsOf: box.url.appendingPathComponent(name), encoding: .utf8)
    }

    func testSavingWritesThePDFBesideTheFileAndSaysSoTheFirstTimeOnly() async throws {
        let factory = Factory()
        let content = try await started(factory: factory)
        content.buffer.replaceText("= Changed\n")
        XCTAssertTrue(content.saveSync())
        await eventually { self.pdf() != nil }
        XCTAssertEqual(pdf(), "%PDF-1.7 exported as PDF")
        await eventually { content.autoExportNotice.token == 1 }
        XCTAssertEqual(content.autoExportNotice.message, "Saved and exported “Report.pdf”.")

        content.buffer.replaceText("= Changed again\n")
        XCTAssertTrue(content.saveSync())
        await eventually { factory.compiler.exports.count == 2 }
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(content.autoExportNotice.token, 1, "later saves are quiet")
        content.cleanup()
    }

    func testTheChosenFormatIsUsed() async throws {
        let factory = Factory()
        let content = try await started(factory: factory, standard: .pdfA2b)
        content.buffer.replaceText("= x\n")
        _ = content.saveSync()
        await eventually { self.pdf() != nil }
        XCTAssertEqual(factory.compiler.exports, [.pdfA2b])
        XCTAssertEqual(pdf(), "%PDF-1.7 exported as PDF/A-2b")
        content.cleanup()
    }

    func testWhenOffASaveWritesNoPDF() async throws {
        let factory = Factory()
        let content = try await started(factory: factory, enabled: false)
        content.buffer.replaceText("= x\n")
        XCTAssertTrue(content.saveSync())
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(pdf())
        XCTAssertTrue(factory.compiler.exports.isEmpty)
        content.cleanup()
    }

    func testSavingADocumentThatHasNotChangedStillRefreshesThePDF() async throws {
        let factory = Factory()
        let content = try await started(factory: factory)
        XCTAssertFalse(content.buffer.isDirty)
        XCTAssertTrue(content.saveSync())
        await eventually { self.pdf() != nil }
        content.cleanup()
    }

    func testSaveAsExportsUnderTheNewName() async throws {
        let factory = Factory()
        let content = try await started(factory: factory)
        let target = box.url.appendingPathComponent("Copy.typ")
        XCTAssertTrue(content.saveAsSync(to: target, isSecurityScoped: false))
        await eventually { self.pdf("Copy.pdf") != nil }
        XCTAssertNil(pdf("Report.pdf"))
        content.cleanup()
    }

    func testAnUntitledDocumentHasNowhereToExportTo() async throws {
        let factory = Factory()
        let content = TypstContent(makeCompiler: factory.make, compileConfig: slowDebounce)
        content.exportOnSavePolicy = { (true, .standard) }
        content.beginCompiling()
        XCTAssertFalse(content.saveSync(), "an untitled buffer is not saved in place")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(factory.compiler.exports.isEmpty)
        content.cleanup()
    }

    func testClosingTheTabStopsAPendingExportQuietly() async throws {
        let factory = Factory()
        let content = try await started(factory: factory)
        content.buffer.replaceText("= x\n")
        _ = content.saveSync()
        content.cleanup()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(content.autoExportNotice.token, 0, "nothing is said for a tab that is gone")
    }
}

// MARK: - T6.7: several files in one project tab

@MainActor
final class TypstProjectTabTests: XCTestCase {
    private var box: Sandbox!
    private var root: URL { box.url.resolvingSymlinksInPath() }

    override func setUpWithError() throws {
        box = try Sandbox()
        try FileManager.default.createDirectory(at: box.url.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: box.url.appendingPathComponent("assets"), withIntermediateDirectories: true)
        _ = try box.file("main.typ", "#include \"chapters/a.typ\"\n")
        _ = try box.file("chapters/a.typ", "= A\n")
        _ = try box.file("chapters/b.typ", "= B\n")
        _ = try box.file("refs.bib", "@book{x}\n")
        _ = try box.file(".hidden.typ", "x")
        try Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0, 0]).write(to: box.url.appendingPathComponent("assets/p.png"))
    }

    override func tearDown() async throws { box.remove() }

    private func project(factory: Factory = Factory(), main: String = "main.typ",
                         config: TypstCompileServiceConfig = slowDebounce) throws -> TypstContent {
        let url = box.url.appendingPathComponent(main)
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: config)
        content.attachProject(root: box.url, main: main)
        return content
    }

    // The model

    func testOpeningAFileKeepsTheOrderAndTheMainFileFirst() throws {
        let content = try project()
        XCTAssertTrue(content.showFile("chapters/b.typ"))
        XCTAssertTrue(content.showFile("chapters/a.typ"))
        XCTAssertEqual(content.projectFiles?.order, ["main.typ", "chapters/b.typ", "chapters/a.typ"])
        XCTAssertEqual(content.projectFiles?.active, "chapters/a.typ")
        XCTAssertEqual(content.activeBuffer.text, "= A\n")
        XCTAssertEqual(content.buffer.text, "#include \"chapters/a.typ\"\n", "the document's own file stays the main one")
    }

    func testOpeningAnOpenFileDoesNotReadItAgain() throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= edited\n")
        content.showFile("main.typ")
        XCTAssertTrue(content.showFile("chapters/a.typ"))
        XCTAssertEqual(content.activeBuffer.text, "= edited\n")
        XCTAssertEqual(content.projectFiles?.order.count, 2)
    }

    func testFilesThatCannotBeOpened() throws {
        let content = try project()
        XCTAssertFalse(content.showFile("nope.typ"));              XCTAssertEqual(content.openFailure, .notInProject)
        XCTAssertFalse(content.showFile("chapters"));              XCTAssertEqual(content.openFailure, .notInProject)
        XCTAssertFalse(content.showFile(".hidden.typ"));           XCTAssertEqual(content.openFailure, .notInProject)
        XCTAssertFalse(content.showFile("../outside.typ"));        XCTAssertEqual(content.openFailure, .notInProject)
        XCTAssertFalse(content.showFile("/etc/hosts"));            XCTAssertEqual(content.openFailure, .notInProject)
        XCTAssertFalse(content.showFile("assets/p.png"));          XCTAssertEqual(content.openFailure, .notText)
        XCTAssertEqual(content.projectFiles?.order, ["main.typ"])
        XCTAssertEqual(content.projectFiles?.active, "main.typ")
    }

    func testALinkOutOfTheFolderCannotBeOpened() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-out-\(UUID().uuidString).typ")
        try Data("secret".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: box.url.appendingPathComponent("link.typ"), withDestinationURL: outside)
        let content = try project()
        XCTAssertFalse(content.showFile("link.typ"))
        XCTAssertEqual(content.openFailure, .notInProject)
    }

    func testClosingAFile() throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.showFile("chapters/b.typ")
        XCTAssertTrue(content.closeFile("chapters/b.typ"))
        XCTAssertEqual(content.projectFiles?.active, "chapters/a.typ", "the file opened before takes over")
        XCTAssertFalse(content.closeFile("main.typ"), "the main file stays")
        XCTAssertEqual(content.projectFiles?.order, ["main.typ", "chapters/a.typ"])
    }

    func testAFileWithUnsavedChangesDoesNotClose() throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= changed\n")
        XCTAssertFalse(content.closeFile("chapters/a.typ"))
        XCTAssertEqual(content.projectFiles?.order.count, 2)
        content.discardFile("chapters/a.typ")
        XCTAssertEqual(content.projectFiles?.order, ["main.typ"])
        XCTAssertFalse(content.isDirty)
    }

    func testTheMainFileCannotBeDiscarded() throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.discardFile("main.typ")
        XCTAssertEqual(content.projectFiles?.order, ["main.typ", "chapters/a.typ"])
    }

    func testUndoFollowsTheFileBeingEdited() throws {
        let content = try project()
        let mainManager = content.undoManager
        content.showFile("chapters/a.typ")
        XCTAssertTrue(content.undoManager === content.activeBuffer.undo.manager)
        XCTAssertFalse(content.undoManager === mainManager)
        content.showFile("main.typ")
        XCTAssertTrue(content.undoManager === mainManager)
    }

    // Dirty and save

    func testAnotherFilesChangesCountAsUnsaved() throws {
        let content = try project()
        XCTAssertFalse(content.isDirty)
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= changed\n")
        XCTAssertTrue(content.isDirty)
        XCTAssertFalse(content.buffer.isDirty)
    }

    func testSaveWritesEveryChangedFileAndOnlyThose() throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.showFile("chapters/b.typ")
        content.activeBuffer.replaceText("= B changed\n")
        content.buffer.replaceText("main changed\n")
        XCTAssertTrue(content.saveSync())
        XCTAssertEqual(try String(contentsOf: box.url.appendingPathComponent("chapters/b.typ"), encoding: .utf8), "= B changed\n")
        XCTAssertEqual(try String(contentsOf: box.url.appendingPathComponent("main.typ"), encoding: .utf8), "main changed\n")
        XCTAssertEqual(try String(contentsOf: box.url.appendingPathComponent("chapters/a.typ"), encoding: .utf8), "= A\n")
        XCTAssertFalse(content.isDirty)
    }

    func testSaveWithOnlyAnotherFileChangedStillWritesIt() throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= only A\n")
        XCTAssertTrue(content.saveSync())
        XCTAssertEqual(try String(contentsOf: box.url.appendingPathComponent("chapters/a.typ"), encoding: .utf8), "= only A\n")
        XCTAssertFalse(content.isDirty)
    }

    func testAFailedWriteOfAnotherFileFailsTheSave() throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= changed\n")
        let folder = box.url.appendingPathComponent("chapters")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        XCTAssertFalse(content.saveSync())
        XCTAssertTrue(content.isDirty)
    }

    func testQuitSaveWritesOtherFilesToo() async throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= quit\n")
        let manager = TabManager()
        let context = QuitSaveContext(session: TabSession(), owner: { manager }, reveal: {})
        let saved = await content.saveForQuitInBackground(context: context, whileApproved: { true })
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: box.url.appendingPathComponent("chapters/a.typ"), encoding: .utf8), "= quit\n")
        XCTAssertFalse(content.isDirty)
    }

    func testAProjectHasNoSaveAs() throws {
        XCTAssertFalse(try project().canSaveAs)
    }

    // The compiler

    func testTheCompilerRootsInTheFolderAndCompilesTheMainFile() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        XCTAssertEqual(factory.locations, [TypstProjectLocation(root: root, main: "main.typ")])
        content.cleanup()
    }

    func testAMainFileInASubfolderIsNamedFromTheRoot() async throws {
        let factory = Factory()
        let content = try project(factory: factory, main: "chapters/a.typ")
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        XCTAssertEqual(factory.locations, [TypstProjectLocation(root: root, main: "chapters/a.typ")])
        XCTAssertEqual(factory.compiler.overlays.first?.path, "chapters/a.typ")
        content.cleanup()
    }

    func testEditsOfAnotherFileGoToTheCompilerUnderItsPath() async throws {
        let factory = Factory()
        let content = try project(factory: factory, config: fastDebounce)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        content.showFile("chapters/a.typ")
        let before = factory.compiler.compiles
        content.activeBuffer.replaceText("= A edited\n")
        await eventually { factory.compiler.compiles > before }
        XCTAssertTrue(factory.compiler.overlays.contains { $0.path == "chapters/a.typ" && $0.text == "= A edited\n" })
        content.cleanup()
    }

    func testFilesOpenBeforeTheCompilerStartedAreSentWithTheirText() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= before start\n")
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        XCTAssertTrue(factory.compiler.overlays.contains { $0.path == "chapters/a.typ" && $0.text == "= before start\n" })
        content.cleanup()
    }

    func testACompletionIsAskedAboutTheFileBeingEdited() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        content.showFile("chapters/b.typ")
        _ = await content.compilation?.completions(text: "= B2\n", caret: 1, explicit: true)
        XCTAssertTrue(factory.compiler.overlays.contains { $0.path == "chapters/b.typ" && $0.text == "= B2\n" })
        content.cleanup()
    }

    func testAClickOnThePreviewFromAnotherFileOpensIt() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { content.status == .upToDate }
        factory.compiler.jumpAnswer = .source(file: "chapters/b.typ", package: nil, byteOffset: 2)
        content.jumpToSource(page: 1, x: 1, y: 1)
        await eventually { content.sourceJump.range != nil }
        XCTAssertEqual(content.projectFiles?.active, "chapters/b.typ")
        XCTAssertEqual(content.sourceJump.range, TypstSourceJump.range(in: "= B\n", offset: 2))
        content.cleanup()
    }

    func testAClickFromAFileThatCannotBeOpenedDoesNothing() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { content.status == .upToDate }
        factory.compiler.jumpAnswer = .source(file: "missing.typ", package: nil, byteOffset: 0)
        content.jumpToSource(page: 1, x: 1, y: 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(content.sourceJump.range)
        XCTAssertEqual(content.projectFiles?.active, "main.typ")
        content.cleanup()
    }

    func testDiagnosticsOfAnotherFileAreReadAgainstThatFilesText() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.showFile("chapters/a.typ")
        content.showFile("main.typ")
        factory.compiler.pdf = nil
        factory.compiler.diagnostics = [TypstDiagnostic(severity: .error, message: "bad",
            location: TypstLocation(file: "chapters/a.typ", package: nil, start: 2, end: 3), hints: [], trace: [])]
        content.beginCompiling()
        await eventually { content.diagnostics.errorCount == 1 }
        let item = try XCTUnwrap(content.diagnostics.byFile["chapters/a.typ"]?.first)
        XCTAssertEqual(item.line, 1)
        XCTAssertEqual(item.utf16Range, 2..<3)
        content.cleanup()
    }

    func testDiagnosticsOfAFileThatIsNotOpenAreReadFromTheDisk() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        factory.compiler.pdf = nil
        factory.compiler.diagnostics = [TypstDiagnostic(severity: .error, message: "bad",
            location: TypstLocation(file: "chapters/b.typ", package: nil, start: 2, end: 3), hints: [], trace: [])]
        content.beginCompiling()
        await eventually { content.diagnostics.errorCount == 1 }
        XCTAssertEqual(content.diagnostics.byFile["chapters/b.typ"]?.first?.utf16Range, 2..<3)
        content.cleanup()
    }

    func testTheUnderlinesAreThoseOfTheFileBeingEdited() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        factory.compiler.pdf = nil
        factory.compiler.diagnostics = [
            TypstDiagnostic(severity: .error, message: "in main", location: TypstLocation(file: "main.typ", package: nil, start: 0, end: 3), hints: [], trace: []),
            TypstDiagnostic(severity: .error, message: "in a", location: TypstLocation(file: "chapters/a.typ", package: nil, start: 2, end: 3), hints: [], trace: [])]
        content.beginCompiling()
        await eventually { content.diagnostics.errorCount == 2 }
        XCTAssertEqual(content.underlineSet.marks.map(\.range), [0..<3])
        content.showFile("chapters/a.typ")
        XCTAssertEqual(content.underlineSet.marks.map(\.range), [2..<3])
        content.cleanup()
    }

    func testFindSearchesTheFileBeingEdited() throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.find.setQuery("A")
        content.find.runSearch()
        XCTAssertEqual(content.find.resultCount, 1, "A is in `= A`, not in the main file")
    }
}

// MARK: - T6.8: the folder changes on disk

@MainActor
final class TypstProjectDiskTests: XCTestCase {
    private var box: Sandbox!

    override func setUpWithError() throws {
        box = try Sandbox()
        try FileManager.default.createDirectory(at: box.url.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        _ = try box.file("main.typ", "#include \"chapters/a.typ\"\n")
        _ = try box.file("chapters/a.typ", "= A\n")
        _ = try box.file("chapters/b.typ", "= B\n")
    }

    override func tearDown() async throws { box.remove() }

    private func project(factory: Factory = Factory()) throws -> TypstContent {
        let url = box.url.appendingPathComponent("main.typ")
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: factory.make, compileConfig: slowDebounce)
        content.attachProject(root: box.url, main: "main.typ")
        return content
    }

    /// Writes `text` into the file with a modification date that is certainly different from the one read.
    private func writeOutside(_ path: String, _ text: String, ahead: TimeInterval = 30) throws {
        let url = box.url.appendingPathComponent(path)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(ahead)], ofItemAtPath: url.path)
    }

    private func conflicts(_ content: TypstContent) -> ConflictLog {
        let log = ConflictLog()
        content.diskConflictHandler = { path, _, conflict in
            switch conflict {
            case .modified(let loaded): log.add("\(path): modified \(loaded.text.trimmingCharacters(in: .newlines))")
            case .missing: log.add("\(path): missing")
            }
        }
        return log
    }

    final class ConflictLog {
        var entries: [String] = []
        func add(_ entry: String) { entries.append(entry) }
    }

    // What an open file does when the disk changes

    func testACleanFileIsReloadedAndSaid() async throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        try writeOutside("chapters/a.typ", "= A from outside\n")
        await content.checkOpenFiles(["chapters/a.typ"])
        XCTAssertEqual(content.projectFiles?.buffer(for: "chapters/a.typ")?.text, "= A from outside\n")
        XCTAssertEqual(content.reloadNotice.names, ["chapters/a.typ"])
        XCTAssertEqual(content.reloadNotice.token, 1)
        XCTAssertFalse(content.isDirty)
    }

    func testAFileWithUnsavedChangesIsHandedToTheHostAndKeepsTheReadersText() async throws {
        let content = try project()
        let log = conflicts(content)
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= mine\n")
        try writeOutside("chapters/a.typ", "= theirs\n")
        await content.checkOpenFiles(["chapters/a.typ"])
        XCTAssertEqual(log.entries, ["chapters/a.typ: modified = theirs"])
        XCTAssertEqual(content.activeBuffer.text, "= mine\n")
        XCTAssertEqual(content.reloadNotice.token, 0)
    }

    func testTheHostCanTakeTheDisksVersion() async throws {
        let content = try project()
        content.diskConflictHandler = { _, buffer, conflict in
            if case .modified(let loaded) = conflict { buffer.reload(from: loaded) }
        }
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= mine\n")
        try writeOutside("chapters/a.typ", "= theirs\n")
        await content.checkOpenFiles(nil)
        XCTAssertEqual(content.activeBuffer.text, "= theirs\n")
        XCTAssertFalse(content.isDirty)
    }

    func testKeepingMineIsNotAskedAgain() async throws {
        let content = try project()
        let log = conflicts(content)
        content.diskConflictHandler = { [log] path, buffer, conflict in
            if case .modified(let loaded) = conflict { log.add("asked"); buffer.acknowledgeDisk(date: loaded.modificationDate) }
        }
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= mine\n")
        try writeOutside("chapters/a.typ", "= theirs\n")
        await content.checkOpenFiles(nil)
        await content.checkOpenFiles(nil)
        XCTAssertEqual(log.entries, ["asked"])
    }

    func testACleanFileThatIsGoneClosesAndIsSaid() async throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.showFile("chapters/b.typ")
        try FileManager.default.removeItem(at: box.url.appendingPathComponent("chapters/b.typ"))
        await content.checkOpenFiles(["chapters/b.typ"])
        XCTAssertEqual(content.projectFiles?.order, ["main.typ", "chapters/a.typ"])
        XCTAssertEqual(content.projectFiles?.active, "chapters/a.typ")
        XCTAssertEqual(content.reloadNotice.names, ["chapters/b.typ"])
    }

    func testAFileThatIsGoneUnderUnsavedChangesIsHandedToTheHost() async throws {
        let content = try project()
        let log = conflicts(content)
        content.showFile("chapters/b.typ")
        content.activeBuffer.replaceText("= typed\n")
        try FileManager.default.removeItem(at: box.url.appendingPathComponent("chapters/b.typ"))
        await content.checkOpenFiles(nil)
        XCTAssertEqual(log.entries, ["chapters/b.typ: missing"])
        XCTAssertEqual(content.projectFiles?.order.count, 2, "it stays open")
        XCTAssertEqual(content.activeBuffer.text, "= typed\n")
    }

    func testTheMainFileGoneIsTheHostsToDecideEvenWhenClean() async throws {
        let content = try project()
        let log = conflicts(content)
        try FileManager.default.removeItem(at: box.url.appendingPathComponent("main.typ"))
        await content.checkOpenFiles(nil)
        XCTAssertEqual(log.entries, ["main.typ: missing"])
        XCTAssertEqual(content.projectFiles?.order, ["main.typ"])
    }

    func testTheMainFileIsReloadedToo() async throws {
        let content = try project()
        try writeOutside("main.typ", "= new main\n")
        await content.checkOpenFiles(["main.typ"])
        XCTAssertEqual(content.buffer.text, "= new main\n")
        XCTAssertEqual(content.reloadNotice.names, ["main.typ"])
    }

    func testFilesNotNamedAreNotLookedAt() async throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        content.showFile("chapters/b.typ")
        try writeOutside("chapters/a.typ", "= changed\n")
        await content.checkOpenFiles(["chapters/b.typ"])
        XCTAssertEqual(content.projectFiles?.buffer(for: "chapters/a.typ")?.text, "= A\n")
    }

    func testAnUnchangedDateReadsNothing() async throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        await content.checkOpenFiles(nil)
        XCTAssertEqual(content.reloadNotice.token, 0)
    }

    func testOurOwnSaveIsNotAChange() async throws {
        let content = try project()
        let log = conflicts(content)
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("= saved\n")
        XCTAssertTrue(content.saveSync())
        await content.checkOpenFiles(nil)
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertEqual(content.reloadNotice.token, 0)
        XCTAssertEqual(content.activeBuffer.text, "= saved\n")
    }

    func testATouchedFileWithTheSameTextOnlyUpdatesTheDate() async throws {
        let content = try project()
        let log = conflicts(content)
        content.showFile("chapters/a.typ")
        let buffer = try XCTUnwrap(content.projectFiles?.buffer(for: "chapters/a.typ"))
        buffer.replaceText("= typed\n")   // dirty, so a reload would be a conflict
        buffer.replaceText("= A\n")
        try writeOutside("chapters/a.typ", "= A\n")
        let newDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: box.url.appendingPathComponent("chapters/a.typ").path)[.modificationDate] as? Date)
        await content.checkOpenFiles(nil)
        XCTAssertEqual(buffer.referenceModificationDate, newDate, "the date is taken, so it is not looked at again")
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertEqual(content.reloadNotice.token, 0)
    }

    func testLosingTrackLooksAtEveryOpenFile() async throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        try writeOutside("chapters/a.typ", "= everything again\n")
        await content.folderChanged(TypstFileWatcher.Batch(paths: [], rootGone: false, rescan: true))
        XCTAssertEqual(content.projectFiles?.buffer(for: "chapters/a.typ")?.text, "= everything again\n")
    }

    func testABatchReachesTheCompilerAndTheTreeCounter() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        await content.folderChanged(TypstFileWatcher.Batch(paths: ["assets/p.png"], rootGone: false, rescan: false))
        await eventually { factory.compiler.invalidated.contains("assets/p.png") }
        XCTAssertGreaterThan(content.folderChanges, 0)
        content.cleanup()
    }

    func testACompilerMadeAgainShowsItsResultsAfterTheOnesAlreadyShown() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        for _ in 0..<3 {
            let before = factory.compiler.compiles
            content.compilation?.request(.manual)
            await eventually { factory.compiler.compiles > before }
        }
        await eventually { content.diagnostics.generation >= 4 }
        let shown = content.diagnostics.generation
        // The new compiler counts from 1 again; its first result must still replace what is shown.
        content.compilation?.filesChangedOnDisk(nil)
        await eventually { factory.locations.count == 2 }
        await eventually { content.diagnostics.generation > shown }
        content.cleanup()
    }

    func testChangingTheDownloadSettingMakesTheCompilerAgain() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        let before = factory.compiler.compiles
        NotificationCenter.default.post(name: TypstPackageEnvironment.changedNotification, object: nil)
        await eventually { factory.locations.count == 2 }
        await eventually { factory.compiler.compiles > before }
        content.cleanup()
    }

    func testAStoppedTabIgnoresTheDownloadSetting() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        content.cleanup()
        NotificationCenter.default.post(name: TypstPackageEnvironment.changedNotification, object: nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(factory.locations.count, 1)
    }

    private func projectFetching(factory: Factory, cache: URL, network: Bool = true, source: String) throws -> TypstContent {
        try Data(source.utf8).write(to: box.url.appendingPathComponent("main.typ"))
        let environment = TypstPackageEnvironment(cacheDirectory: cache, localDirectory: nil, allowsNetwork: network)
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: box.url.appendingPathComponent("main.typ")),
                                   makeCompiler: factory.make, compileConfig: slowDebounce, packageEnvironment: { environment })
        content.attachProject(root: box.url, main: "main.typ")
        return content
    }

    func testWhileACompilationFetchesAPackageTheStatusSaysSoAndThenItDoesNot() async throws {
        let factory = Factory()
        factory.compiler.delay = 0.6
        let cache = box.url.appendingPathComponent("cache")
        let content = try projectFetching(factory: factory, cache: cache, source: "#import \"@preview/oxifmt:0.2.1\": strfmt\n")
        content.beginCompiling()
        await eventually { content.downloadingPackages == ["@preview/oxifmt:0.2.1"] }
        XCTAssertEqual(content.status, .downloading(count: 1))
        await eventually { !content.isCompiling }
        XCTAssertEqual(content.downloadingPackages, [])
        XCTAssertNotEqual(content.status, .downloading(count: 1))
        content.cleanup()
    }

    func testAPackageAlreadyKeptIsNotAnnounced() async throws {
        let factory = Factory()
        factory.compiler.delay = 0.4
        let cache = box.url.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: cache.appendingPathComponent("preview/oxifmt/0.2.1"), withIntermediateDirectories: true)
        let content = try projectFetching(factory: factory, cache: cache, source: "#import \"@preview/oxifmt:0.2.1\": strfmt\n")
        content.beginCompiling()
        await eventually { content.isCompiling }
        XCTAssertEqual(content.downloadingPackages, [])
        XCTAssertEqual(content.status, .compiling)
        await eventually { !content.isCompiling }
        content.cleanup()
    }

    func testWithDownloadsOffNothingIsAnnounced() async throws {
        let factory = Factory()
        factory.compiler.delay = 0.4
        let content = try projectFetching(factory: factory, cache: box.url.appendingPathComponent("cache"), network: false,
                                          source: "#import \"@preview/oxifmt:0.2.1\": strfmt\n")
        content.beginCompiling()
        await eventually { content.isCompiling }
        XCTAssertEqual(content.downloadingPackages, [])
        await eventually { !content.isCompiling }
        content.cleanup()
    }

    func testAPackageImportedFromAnotherOpenFileIsAnnouncedToo() async throws {
        let factory = Factory()
        factory.compiler.delay = 0.6
        let cache = box.url.appendingPathComponent("cache")
        let content = try projectFetching(factory: factory, cache: cache, source: "#include \"chapters/a.typ\"\n")
        content.showFile("chapters/a.typ")
        content.activeBuffer.replaceText("#import \"@preview/other:1.0.0\"\n")
        content.beginCompiling()
        await eventually { content.downloadingPackages == ["@preview/other:1.0.0"] }
        await eventually { !content.isCompiling }
        content.cleanup()
    }

    func testAddingAFontFolderMakesTheCompilerAgain() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        let before = factory.compiler.compiles
        NotificationCenter.default.post(name: TypstUserFontFolders.changedNotification, object: nil)
        await eventually { factory.locations.count == 2 }
        await eventually { factory.compiler.compiles > before }
        content.cleanup()
    }

    func testAStoppedTabIgnoresFontFolderChanges() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        content.cleanup()
        NotificationCenter.default.post(name: TypstUserFontFolders.changedNotification, object: nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(factory.locations.count, 1)
    }

    func testAChangeInTheFontsFolderMakesTheCompilerAgain() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        await content.folderChanged(TypstFileWatcher.Batch(paths: ["fonts/Body.ttf"], rootGone: false, rescan: false))
        await eventually { factory.locations.count == 2 }
        XCTAssertTrue(factory.compiler.invalidated.isEmpty, "the compiler is made again rather than told about a file")
        content.cleanup()
    }

    func testAChangeOutsideTheFontsFolderKeepsTheCompiler() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        await content.folderChanged(TypstFileWatcher.Batch(paths: ["fonts2/Body.ttf", "chapters/fonts"], rootGone: false, rescan: false))
        await eventually { factory.compiler.invalidated.contains("fonts2/Body.ttf") }
        XCTAssertEqual(factory.locations.count, 1)
        content.cleanup()
    }

    // What reaches the compiler

    func testAChangedFileIsForgottenByTheCompiler() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        let before = factory.compiler.compiles
        content.compilation?.filesChangedOnDisk(["assets/p.png", "chapters/a.typ"])
        await eventually { factory.compiler.compiles > before }
        XCTAssertEqual(factory.compiler.invalidated, ["assets/p.png", "chapters/a.typ"])
        content.cleanup()
    }

    func testLosingTrackMakesTheCompilerAgain() async throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.beginCompiling()
        await eventually { factory.compiler.compiles >= 1 }
        content.compilation?.filesChangedOnDisk(nil)
        await eventually { factory.locations.count == 2 }
        content.cleanup()
    }

    func testNothingIsSentBeforeCompilingStarted() throws {
        let factory = Factory()
        let content = try project(factory: factory)
        content.compilation?.filesChangedOnDisk(["a.typ"])
        XCTAssertTrue(factory.compiler.invalidated.isEmpty)
    }

    // The watcher, end to end

    func testAFileChangedByAnotherAppReachesTheOpenBuffer() async throws {
        let content = try project()
        content.showFile("chapters/a.typ")
        try await Task.sleep(nanoseconds: 400_000_000)
        try writeOutside("chapters/a.typ", "= via the watcher\n", ahead: 0)
        await eventually(timeout: 15) { content.projectFiles?.buffer(for: "chapters/a.typ")?.text == "= via the watcher\n" }
        XCTAssertGreaterThan(content.folderChanges, 0)
        content.cleanup()
    }

    func testANewFileBumpsTheTreeCounter() async throws {
        let content = try project()
        try await Task.sleep(nanoseconds: 400_000_000)
        let before = content.folderChanges
        _ = try box.file("chapters/new.typ", "= new\n")
        await eventually(timeout: 15) { content.folderChanges > before }
        content.cleanup()
    }

    func testTheFolderBeingDeletedIsSaid() async throws {
        let content = try project()
        try await Task.sleep(nanoseconds: 400_000_000)
        try FileManager.default.removeItem(at: box.url)
        await eventually(timeout: 15) { content.folderIsGone }
        XCTAssertFalse(content.buffer.text.isEmpty, "the open text stays")
        content.cleanup()
    }

    func testNothingIsWatchedAfterTheTabClosed() async throws {
        let content = try project()
        try await Task.sleep(nanoseconds: 400_000_000)
        content.cleanup()
        let before = content.folderChanges
        _ = try box.file("late.typ", "x")
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(content.folderChanges, before)
    }

    func testASingleFileTabWatchesNothing() async throws {
        let url = box.url.appendingPathComponent("main.typ")
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: url), makeCompiler: Factory().make, compileConfig: slowDebounce)
        _ = try box.file("other.typ", "x")
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(content.folderChanges, 0)
    }
}
