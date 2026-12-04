import Foundation
import Testing
@testable import TypstCore
@testable import TypstServices

// MARK: - Test doubles and helpers

/// A compiler that does no work but can be held, slowed, or made to fail, and that records what it was asked.
private final class FakeCompiler: TypstCompiling, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var started: [UInt64] = []
    private var returned = 0
    private var running = 0
    private var maxRunning = 0
    private var holdNextCompile = false
    private var failure: TypstError?
    private var overlayFailure: TypstError?
    private var overlays: [String: String] = [:]
    private var overlaysAtCompile: [[String: String]] = []
    var delay: TimeInterval = 0
    private var completionCalls: [(file: String, offset: Int, explicit: Bool, overlay: String?)] = []
    private var completionAnswer: TypstCompletions?
    var completionRequests: [(file: String, offset: Int, explicit: Bool, overlay: String?)] { lock.withLock { completionCalls } }
    func answerCompletions(with value: TypstCompletions?) { lock.withLock { completionAnswer = value } }
    private var jumpCalls: [(page: Int, x: Double, y: Double)] = []
    private var jumpAnswer: TypstJump?
    var jumpRequests: [(page: Int, x: Double, y: Double)] { lock.withLock { jumpCalls } }
    func answerJumps(with value: TypstJump?) { lock.withLock { jumpAnswer = value } }
    private var exportLog: [String] = []
    private var exportStandards: [TypstPDFStandard] = []
    private var exportOverlays: [String?] = []
    private var exportFailure: TypstError?
    /// How long an export takes, so a request that arrives meanwhile can be seen to wait.
    var exportDelay: TimeInterval = 0
    /// What happened, in order: "compile", "export-start", "export-end".
    var events: [String] { lock.withLock { exportLog } }
    var exportRequests: [TypstPDFStandard] { lock.withLock { exportStandards } }
    var overlaysSeenByExports: [String?] { lock.withLock { exportOverlays } }
    func failExports(_ error: TypstError?) { lock.withLock { exportFailure = error } }
    func exportPDF(standard: TypstPDFStandard) throws -> TypstCompileOutput {
        let (delay, failure, overlay) = lock.withLock { () -> (TimeInterval, TypstError?, String?) in
            exportLog.append("export-start")
            exportStandards.append(standard)
            let text = overlays["main.typ"]
            exportOverlays.append(text)
            return (exportDelay, exportFailure, text)
        }
        _ = overlay
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        lock.withLock { exportLog.append("export-end") }
        if let failure { throw failure }
        return TypstCompileOutput(generation: 0, pdf: Data("%PDF-1.7 \(standard.title)".utf8), pageCount: 1, diagnostics: [], duration: .zero)
    }

    var compileCount: Int { lock.withLock { started.count } }
    var returnedCount: Int { lock.withLock { returned } }
    var generations: [UInt64] { lock.withLock { started } }
    var maxConcurrent: Int { lock.withLock { maxRunning } }
    var currentOverlays: [String: String] { lock.withLock { overlays } }
    var overlaysSeenByCompiles: [[String: String]] { lock.withLock { overlaysAtCompile } }

    /// The next compilation blocks inside `compile` until `release()`.
    func holdNext() { lock.withLock { holdNextCompile = true } }
    func release() { gate.signal() }
    func failNext(_ error: TypstError) { lock.withLock { failure = error } }
    func failOverlays(_ error: TypstError?) { lock.withLock { overlayFailure = error } }

    func setMain(_ path: String) throws {}
    func setOverlay(path: String, text: String) throws {
        try lock.withLock {
            if let overlayFailure { throw overlayFailure }
            overlays[path] = text
        }
    }
    func removeOverlay(path: String) throws { lock.withLock { overlays[path] = nil } }
    func invalidate(path: String) throws {}
    func jump(fromClickOnPage page: Int, x: Double, y: Double) throws -> TypstJump? {
        lock.withLock {
            jumpCalls.append((page, x, y))
            return jumpAnswer
        }
    }
    func completions(file: String, byteOffset: Int, explicit: Bool) throws -> TypstCompletions? {
        lock.withLock {
            completionCalls.append((file, byteOffset, explicit, overlays[file]))
            return completionAnswer
        }
    }

    func compile(generation: UInt64) throws -> TypstCompileOutput {
        let (hold, wait) = lock.withLock { () -> (Bool, TimeInterval) in
            exportLog.append("compile")
            started.append(generation)
            overlaysAtCompile.append(overlays)
            running += 1
            maxRunning = max(maxRunning, running)
            let hold = holdNextCompile
            holdNextCompile = false
            return (hold, delay)
        }
        if hold { gate.wait() }
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        let failure = lock.withLock { () -> TypstError? in
            running -= 1
            returned += 1
            defer { self.failure = nil }
            return self.failure
        }
        if let failure { throw failure }
        return TypstCompileOutput(generation: generation, pdf: Data([1]), pageCount: 1, diagnostics: [], duration: .zero)
    }
}

/// Collects the service's events from a background task.
private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [TypstCompileEvent] = []
    private var done = false

    init(_ service: TypstCompileService) {
        let events = service.events
        Task { [self] in
            for await event in events { lock.withLock { all.append(event) } }
            lock.withLock { done = true }
        }
    }

    var events: [TypstCompileEvent] { lock.withLock { all } }
    var ended: Bool { lock.withLock { done } }
    var finished: [TypstCompileResult] {
        events.compactMap { if case .finished(let result) = $0 { result } else { nil } }
    }
    var startedGenerations: [UInt64] {
        events.compactMap { if case .started(let generation) = $0 { generation } else { nil } }
    }
    /// The `index`th result; a failed expectation rather than a crash when it never came.
    func result(_ index: Int) throws -> TypstCompileResult {
        let results = finished
        try #require(results.indices.contains(index), "result \(index) never arrived")
        return results[index]
    }
    var slowGenerations: [UInt64] {
        events.compactMap { if case .slow(let generation) = $0 { generation } else { nil } }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Polls until `condition` holds; false after `seconds`.
private func waitUntil(_ seconds: Double = 5, _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

private func quiet(_ milliseconds: Int) async {
    try? await Task.sleep(for: .milliseconds(milliseconds))
}

private let fast = TypstCompileServiceConfig(debounce: .milliseconds(30), slowThreshold: .seconds(30), evictAge: nil)

// MARK: - Tests with a controllable compiler

@Suite("TypstCompileService")
struct TypstCompileServiceTests {
    // MARK: Completions

    @Test func completionsSeeTheUnsavedTextAndStartNoCompilation() async throws {
        let fake = FakeCompiler()
        let answer = TypstCompletions(fromByteOffset: 1, items: [])
        fake.answerCompletions(with: answer)
        let service = TypstCompileService(compiler: fake, config: fast)
        let found = try await service.completions(path: "main.typ", text: "#hea", byteOffset: 4, explicit: true)
        #expect(found == answer)
        let call = try #require(fake.completionRequests.first)
        #expect((call.file, call.offset, call.explicit) == ("main.typ", 4, true))
        #expect(call.overlay == "#hea", "the compiler holds the text being completed")
        await quiet(300)
        #expect(fake.compileCount == 0, "asking is not a reason to compile")
        await service.shutdownAndWait()
    }

    @Test func aCompilerWithoutCompletionsAnswersNothingAndAClosedServiceToo() async throws {
        let world = CountingNothing()
        let service = TypstCompileService(compiler: world, config: fast)
        #expect(try await service.completions(path: "main.typ", text: "#", byteOffset: 1, explicit: false) == nil)
        await service.shutdownAndWait()
        let fake = FakeCompiler()
        fake.answerCompletions(with: TypstCompletions(fromByteOffset: 0, items: []))
        let closed = TypstCompileService(compiler: fake, config: fast)
        await closed.shutdownAndWait()
        #expect(try await closed.completions(path: "main.typ", text: "#", byteOffset: 1, explicit: false) == nil)
        #expect(fake.completionRequests.isEmpty)
    }

    // MARK: Exporting

    @Test func anExportCompilesTheTextItIsGivenWithTheChosenStandard() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: fast)
        let output = try await service.exportPDF(path: "main.typ", text: "= Export me\n", standard: .pdfA2b)
        #expect(output.pdf == Data("%PDF-1.7 PDF/A-2b".utf8))
        #expect(fake.exportRequests == [.pdfA2b])
        #expect(fake.overlaysSeenByExports == ["= Export me\n"], "the text as it is now, not as it was last compiled")
        #expect(fake.compileCount == 0, "it is the export that compiles, not a separate run")
        await service.shutdownAndWait()
    }

    @Test func anExportWaitsForACompilationThatIsRunning() async throws {
        let fake = FakeCompiler()
        fake.holdNext()
        let service = TypstCompileService(compiler: fake, config: fast)
        await service.request(.save)
        #expect(await waitUntil { fake.compileCount == 1 })
        let export = Task { try await service.exportPDF(path: "main.typ", text: "= Late\n", standard: .standard) }
        await quiet(250)
        #expect(fake.exportRequests.isEmpty, "the world is busy: the export waits")
        fake.release()
        _ = try await export.value
        #expect(fake.events == ["compile", "export-start", "export-end"])
        await service.shutdownAndWait()
    }

    @Test func aRequestThatComesInDuringAnExportRunsAfterIt() async throws {
        let fake = FakeCompiler()
        fake.exportDelay = 0.4
        let service = TypstCompileService(compiler: fake, config: fast)
        let export = Task { try await service.exportPDF(path: "main.typ", text: "= X\n", standard: .standard) }
        #expect(await waitUntil { fake.events.contains("export-start") })
        try await service.edit(path: "main.typ", text: "= Typed meanwhile\n")
        _ = try await export.value
        #expect(await waitUntil { fake.compileCount >= 1 })
        #expect(fake.events == ["export-start", "export-end", "compile"], "the edit's compilation did not overlap the export")
        await service.shutdownAndWait()
    }

    @Test func aFailedExportIsAnErrorAndTheServiceGoesOn() async throws {
        let fake = FakeCompiler()
        fake.failExports(.panic("boom"))
        let service = TypstCompileService(compiler: fake, config: fast)
        await #expect(throws: TypstError.panic("boom")) {
            try await service.exportPDF(path: "main.typ", text: "x", standard: .standard)
        }
        fake.failExports(nil)
        _ = try await service.exportPDF(path: "main.typ", text: "x", standard: .standard)
        await service.request(.save)
        #expect(await waitUntil { fake.compileCount == 1 }, "normal compilations still run")
        await service.shutdownAndWait()
    }

    @Test func aClosedServiceExportsNothing() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: fast)
        await service.shutdownAndWait()
        await #expect(throws: TypstError.self) {
            try await service.exportPDF(path: "main.typ", text: "x", standard: .standard)
        }
        #expect(fake.exportRequests.isEmpty)
    }

    @Test func aCompilerThatCannotExportSaysSo() async throws {
        let service = TypstCompileService(compiler: CountingNothing(), config: fast)
        await #expect(throws: TypstError.self) {
            try await service.exportPDF(path: "main.typ", text: "x", standard: .standard)
        }
        await service.shutdownAndWait()
    }

    // MARK: Jumping

    @Test func aClosedServiceAnswersNoJumpAndAClosedOneIsNotAsked() async throws {
        let fake = FakeCompiler()
        fake.answerJumps(with: .url("https://example.com"))
        let service = TypstCompileService(compiler: fake, config: fast)
        #expect(try await service.jump(page: 2, x: 10, y: 20) == .url("https://example.com"))
        #expect(fake.jumpRequests.count == 1)
        #expect(fake.jumpRequests.first?.page == 2)
        await service.shutdownAndWait()
        #expect(try await service.jump(page: 2, x: 10, y: 20) == nil)
        #expect(fake.jumpRequests.count == 1, "the compiler is not asked after the service closed")
    }

    // MARK: Coalescing

    @Test func aBurstOfHundredEditsCompilesAtMostTwice() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        for index in 0..<100 { try await service.edit(path: "main.typ", text: "= \(index)") }

        #expect(await waitUntil { events.finished.count >= 1 })
        await quiet(200)
        #expect(fake.compileCount <= 2)
        let last = try #require(events.finished.last)
        #expect(last.generation == 100)
        #expect(last.isLatest)
        #expect(last.reason == .edit)
        await service.shutdownAndWait()
    }

    @Test func editsDuringARunFoldIntoOneFollowUp() async throws {
        let fake = FakeCompiler()
        fake.holdNext()
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        await service.request(.manual)
        #expect(await waitUntil { fake.compileCount == 1 })
        for index in 0..<100 { try await service.edit(path: "main.typ", text: "= \(index)") }
        await quiet(100) // longer than the debounce, still running
        #expect(fake.compileCount == 1)
        #expect(await service.isBusy)

        fake.release()
        #expect(await waitUntil { events.finished.count == 2 })
        await quiet(150)
        #expect(fake.compileCount == 2)
        let first = try events.result(0)
        let second = try events.result(1)
        #expect(first.generation == 1)
        #expect(!first.isLatest)
        #expect(second.generation == 101)
        #expect(second.isLatest)
        #expect(await waitUntil { !fake.generations.isEmpty && fake.returnedCount == 2 })
        await service.shutdownAndWait()
    }

    @Test func generationsGrowAndOnlyOneCompilationRunsAtATime() async throws {
        let fake = FakeCompiler()
        fake.delay = 0.01
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        for index in 0..<60 {
            if index % 7 == 0 { await service.request(.manual) } else { try await service.edit(path: "main.typ", text: "\(index)") }
            if index % 5 == 0 { await quiet(3) }
        }
        #expect(await waitUntil { await !service.isBusy })
        await quiet(100)

        let generations = fake.generations
        #expect(!generations.isEmpty)
        #expect(generations == generations.sorted())
        #expect(Set(generations).count == generations.count)
        #expect(fake.maxConcurrent == 1)
        #expect(events.finished.map(\.generation) == generations)
        #expect(events.finished.last?.isLatest == true)
        await service.shutdownAndWait()
    }

    @Test func eventsComeInOrder() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        await service.request(.manual)
        #expect(await waitUntil { events.finished.count == 1 })
        await service.request(.manual)
        #expect(await waitUntil { events.finished.count == 2 })

        let kinds = events.events.map { event -> String in
            switch event {
            case .started(let generation): "started \(generation)"
            case .slow: "slow"
            case .finished(let result): "finished \(result.generation)"
            }
        }
        #expect(kinds == ["started 1", "finished 1", "started 2", "finished 2"])
        await service.shutdownAndWait()
    }

    // MARK: Debounce and immediate requests

    @Test func eachEditRestartsTheQuietPeriod() async throws {
        let fake = FakeCompiler()
        let config = TypstCompileServiceConfig(debounce: .milliseconds(250), slowThreshold: .seconds(30), evictAge: nil)
        let service = TypstCompileService(compiler: fake, config: config)
        let events = Collector(service)
        let clock = ContinuousClock()

        try await service.edit(path: "main.typ", text: "a")
        await quiet(100)
        try await service.edit(path: "main.typ", text: "b")
        await quiet(100)
        let lastEdit = clock.now
        try await service.edit(path: "main.typ", text: "c")
        await quiet(100)
        #expect(fake.compileCount == 0) // 300 ms since the first edit, but only 100 since the last

        #expect(await waitUntil { events.finished.count == 1 })
        #expect(clock.now - lastEdit >= .milliseconds(200))
        #expect((try events.result(0)).generation == 3)
        await service.shutdownAndWait()
    }

    @Test(arguments: [TypstCompileReason.save, .manual, .fileSystem])
    func everythingButAnEditStartsAtOnce(reason: TypstCompileReason) async throws {
        let fake = FakeCompiler()
        let config = TypstCompileServiceConfig(debounce: .seconds(10), slowThreshold: .seconds(30), evictAge: nil)
        let service = TypstCompileService(compiler: fake, config: config)
        let events = Collector(service)

        await service.request(reason)
        #expect(await waitUntil(2) { events.finished.count == 1 })
        #expect((try events.result(0)).reason == reason)
        await service.shutdownAndWait()
    }

    @Test func anImmediateRequestCancelsTheWaitingEdit() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: TypstCompileServiceConfig(debounce: .milliseconds(100), slowThreshold: .seconds(30), evictAge: nil))
        let events = Collector(service)

        try await service.edit(path: "main.typ", text: "a")
        await service.request(.save)
        #expect(await waitUntil { events.finished.count == 1 })
        await quiet(300) // the edit's own timer would have fired by now
        #expect(fake.compileCount == 1)
        #expect((try events.result(0)).reason == .save)
        await service.shutdownAndWait()
    }

    @Test func aWaitingSaveIsNotWeakenedByALaterEdit() async throws {
        let fake = FakeCompiler()
        fake.holdNext()
        // With a long debounce, only the save's own "start at once" can start the follow-up in time.
        let config = TypstCompileServiceConfig(debounce: .seconds(10), slowThreshold: .seconds(30), evictAge: nil)
        let service = TypstCompileService(compiler: fake, config: config)
        let events = Collector(service)

        await service.request(.manual)
        #expect(await waitUntil { fake.compileCount == 1 })
        await service.request(.save)
        try await service.edit(path: "main.typ", text: "typed after the save")
        fake.release()

        #expect(await waitUntil(2) { events.finished.count == 2 })
        #expect((try events.result(1)).reason == .save)
        #expect((try events.result(1)).generation == 3)
        await service.shutdownAndWait()
    }

    // MARK: Overlays

    @Test func anEditReachesTheCompilerBeforeItCompiles() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        try await service.edit(path: "main.typ", text: "= Hello")
        #expect(await waitUntil { events.finished.count == 1 })
        #expect(fake.overlaysSeenByCompiles == [["main.typ": "= Hello"]])
        await service.shutdownAndWait()
    }

    @Test func aRefusedOverlayRequestsNothing() async throws {
        let fake = FakeCompiler()
        fake.failOverlays(.invalidArgument("not a project path"))
        let service = TypstCompileService(compiler: fake, config: fast)

        await #expect(throws: TypstError.invalidArgument("not a project path")) {
            try await service.edit(path: "../x.typ", text: "")
        }
        #expect(await service.latestGeneration == 0)
        await quiet(100)
        #expect(fake.compileCount == 0)
        await service.shutdownAndWait()
    }

    // MARK: Cancelling

    @Test func cancelPendingForgetsAWaitingEdit() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: fast)

        try await service.edit(path: "main.typ", text: "a")
        #expect(await service.isBusy)
        await service.cancelPending()
        #expect(await !service.isBusy)
        await quiet(150)
        #expect(fake.compileCount == 0)
        await service.shutdownAndWait()
    }

    @Test func cancelPendingLeavesTheRunningCompilationAlone() async throws {
        let fake = FakeCompiler()
        fake.holdNext()
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        await service.request(.manual)
        #expect(await waitUntil { fake.compileCount == 1 })
        await service.request(.save)
        await service.cancelPending()
        fake.release()

        #expect(await waitUntil { events.finished.count == 1 })
        await quiet(150)
        #expect(fake.compileCount == 1)
        await service.shutdownAndWait()
    }

    // MARK: Shutting down

    @Test func shutdownDuringACompilationDiscardsItsResultAndEndsTheStream() async throws {
        let fake = FakeCompiler()
        fake.holdNext()
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        await service.request(.manual)
        #expect(await waitUntil { fake.compileCount == 1 })
        await service.shutdown()
        #expect(await waitUntil { events.ended })

        fake.release()
        #expect(await waitUntil { fake.returnedCount == 1 })
        await quiet(100)
        #expect(events.finished.isEmpty)
        #expect(events.startedGenerations == [1])
    }

    @Test func shutdownAndWaitReturnsOnlyOnceTheCompilationHasFinished() async throws {
        let fake = FakeCompiler()
        fake.holdNext()
        let service = TypstCompileService(compiler: fake, config: fast)

        await service.request(.manual)
        #expect(await waitUntil { fake.compileCount == 1 })
        let returned = Flag()
        Task {
            await service.shutdownAndWait()
            returned.set()
        }
        await quiet(100)
        #expect(!returned.isSet)

        fake.release()
        #expect(await waitUntil { returned.isSet })
        #expect(fake.returnedCount == 1)
    }

    @Test func nothingHappensAfterShutdown() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        try await service.edit(path: "main.typ", text: "pending")
        await service.shutdown()
        await service.shutdown() // twice is fine
        try await service.edit(path: "main.typ", text: "too late")
        await service.request(.manual)
        try await service.setOverlay(path: "other.typ", text: "x")
        try await service.setMain("other.typ")

        await quiet(150)
        #expect(fake.compileCount == 0)
        #expect(fake.currentOverlays == ["main.typ": "pending"])
        #expect(await waitUntil { events.ended })
        #expect(events.events.isEmpty)
    }

    // MARK: Slow compilations and errors

    @Test func aLongCompilationIsAnnounced() async throws {
        let fake = FakeCompiler()
        fake.delay = 0.3
        let config = TypstCompileServiceConfig(debounce: .milliseconds(10), slowThreshold: .milliseconds(60), evictAge: nil)
        let service = TypstCompileService(compiler: fake, config: config)
        let events = Collector(service)

        await service.request(.manual)
        #expect(await waitUntil { events.finished.count == 1 })
        #expect(events.slowGenerations == [1])
        let order = events.events.map { event -> String in
            switch event {
            case .started: "started"
            case .slow: "slow"
            case .finished: "finished"
            }
        }
        #expect(order == ["started", "slow", "finished"])
        await service.shutdownAndWait()
    }

    @Test func aQuickCompilationIsNotAnnounced() async throws {
        let fake = FakeCompiler()
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        await service.request(.manual)
        #expect(await waitUntil { events.finished.count == 1 })
        await quiet(100)
        #expect(events.slowGenerations.isEmpty)
        await service.shutdownAndWait()
    }

    @Test func aFailedCompileIsAResultAndTheServiceKeepsWorking() async throws {
        let fake = FakeCompiler()
        fake.failNext(.state("boom"))
        let service = TypstCompileService(compiler: fake, config: fast)
        let events = Collector(service)

        await service.request(.manual)
        #expect(await waitUntil { events.finished.count == 1 })
        #expect((try events.result(0)).error == .state("boom"))
        #expect((try events.result(0)).output == nil)

        await service.request(.manual)
        #expect(await waitUntil { events.finished.count == 2 })
        #expect((try events.result(1)).error == nil)
        #expect((try events.result(1)).output?.pageCount == 1)
        await service.shutdownAndWait()
    }
}

// MARK: - Integration with a real world

/// A compiler that does the minimum and offers no completions (the protocol's default).
private final class CountingNothing: TypstCompiling, @unchecked Sendable {
    func setMain(_ path: String) throws {}
    func setOverlay(path: String, text: String) throws {}
    func removeOverlay(path: String) throws {}
    func invalidate(path: String) throws {}
    func compile(generation: UInt64) throws -> TypstCompileOutput {
        TypstCompileOutput(generation: generation, pdf: nil, pageCount: 0, diagnostics: [], duration: .zero)
    }
}

/// Counts the compilations a real `TypstWorld` is asked for.
private final class CountingWorld: TypstCompiling, @unchecked Sendable {
    let world: TypstWorld
    private let lock = NSLock()
    private var count = 0
    var compileCount: Int { lock.withLock { count } }

    init(_ world: TypstWorld) { self.world = world }

    func setMain(_ path: String) throws { try world.setMain(path) }
    func setOverlay(path: String, text: String) throws { try world.setOverlay(path: path, text: text) }
    func removeOverlay(path: String) throws { try world.removeOverlay(path: path) }
    func invalidate(path: String) throws { try world.invalidate(path: path) }
    func compile(generation: UInt64) throws -> TypstCompileOutput {
        lock.withLock { count += 1 }
        return try world.compile(generation: generation)
    }
    func jump(fromClickOnPage page: Int, x: Double, y: Double) throws -> TypstJump? {
        try world.jump(fromClickOnPage: page, x: x, y: y)
    }
    func previewTarget(file: String, byteOffset: Int) throws -> (page: Int, x: Double, y: Double)? {
        try world.previewTarget(file: file, byteOffset: byteOffset)
    }
    func exportPDF(standard: TypstPDFStandard) throws -> TypstCompileOutput {
        try world.exportPDF(standard: standard)
    }
}

@Suite("TypstCompileService with a real world")
struct TypstCompileServiceIntegrationTests {
    @Test func aHundredRapidEditsCompileAtMostTwiceAndTheLastTextWins() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("glossa-typstcore-service-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = "#set page(width: 10cm, height: 6cm, margin: 1cm)\n"
        try (page + "= Start\n").write(to: folder.appendingPathComponent("main.typ"), atomically: true, encoding: .utf8)

        let engine = try TypstEngine()
        let counting = CountingWorld(try engine.makeWorld(root: folder, main: "main.typ"))
        let config = TypstCompileServiceConfig(debounce: .milliseconds(40), slowThreshold: .seconds(30), evictAge: 10)
        let service = TypstCompileService(compiler: counting, config: config)
        let events = Collector(service)

        for index in 0..<99 { try await service.edit(path: "main.typ", text: page + "= Version \(index)\n") }
        try await service.edit(path: "main.typ", text: page + "#(\n") // the last text has an error

        #expect(await waitUntil(20) { events.finished.last?.isLatest == true })
        let last = try #require(events.finished.last)
        #expect(counting.compileCount <= 2)
        #expect(last.generation == 100)
        #expect(last.output?.hasErrors == true) // the last text, not an earlier one

        // Fixing the text and saving gives a clean document with a PDF.
        try await service.edit(path: "main.typ", text: page + "= Fixed\n")
        await service.request(.save)
        #expect(await waitUntil(20) { events.finished.last?.generation == 102 })
        let fixed = try #require(events.finished.last)
        #expect(fixed.output?.hasErrors == false)
        #expect(fixed.output?.pageCount == 1)
        #expect(fixed.output?.pdf?.isEmpty == false)
        #expect(fixed.reason == .save)

        await service.shutdownAndWait()
        #expect(await waitUntil { events.ended })
    }

    /// The acceptance of T5.1: a click on a heading on page 3 leads to its place in the source.
    @Test func aClickOnAHeadingOnThePageThreeLeadsToItsLineInTheSource() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("glossa-typstcore-jump-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = "#set page(width: 10cm, height: 6cm, margin: 1cm)\n"
        let source = page + "= One\n#pagebreak()\n= Two\n#pagebreak()\n= Third page title é😀\n"
        try source.write(to: folder.appendingPathComponent("main.typ"), atomically: true, encoding: .utf8)

        let engine = try TypstEngine()
        let counting = CountingWorld(try engine.makeWorld(root: folder, main: "main.typ"))
        let service = TypstCompileService(compiler: counting,
                                          config: TypstCompileServiceConfig(debounce: .milliseconds(40), slowThreshold: .seconds(30), evictAge: 10))
        let events = Collector(service)
        try await service.edit(path: "main.typ", text: source)
        await service.request(.save)
        #expect(await waitUntil(20) { events.finished.last?.output?.pageCount == 3 })

        // Where the title landed in the preview, then a click just inside it: what a reader's double click does.
        let titleByte = source.utf8.count - "Third page title é😀\n".utf8.count
        let landed = try #require(try counting.world.previewPositions(file: "main.typ", byteOffset: titleByte).first)
        #expect(landed.page == 3)
        let jump = try #require(try await service.jump(page: landed.page, x: landed.x + 1, y: landed.y - 2))
        guard case .source(let file, let package, let byteOffset) = jump else {
            Issue.record("not a source jump: \(jump)")
            return
        }
        #expect(file == "main.typ")
        #expect(package == nil)
        #expect(byteOffset >= titleByte && byteOffset <= source.utf8.count, "inside the title's line: \(byteOffset) vs \(titleByte)")

        // Nothing under a click on the margin of a page, and none on a page that does not exist.
        #expect(try await service.jump(page: 3, x: 1, y: 1) == nil)
        #expect(try await service.jump(page: 9, x: 50, y: 50) == nil)
        await service.shutdownAndWait()
    }

    /// T5.2: the cursor in the third heading's text leads to the third page; a comment leads nowhere.
    @Test func theCursorInAHeadingOnThePageThreeLeadsToThatPage() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("glossa-typstcore-reveal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = "#set page(width: 10cm, height: 6cm, margin: 1cm)\n"
        let comment = "// just a note\n"
        let source = page + "= One\n#pagebreak()\n= Two\n#pagebreak()\n" + comment + "= Third page title é😀\n"
        try source.write(to: folder.appendingPathComponent("main.typ"), atomically: true, encoding: .utf8)

        let engine = try TypstEngine()
        let counting = CountingWorld(try engine.makeWorld(root: folder, main: "main.typ"))
        let service = TypstCompileService(compiler: counting,
                                          config: TypstCompileServiceConfig(debounce: .milliseconds(40), slowThreshold: .seconds(30), evictAge: 10))
        let events = Collector(service)
        try await service.edit(path: "main.typ", text: source)
        await service.request(.save)
        #expect(await waitUntil(20) { events.finished.last?.output?.pageCount == 3 })

        let titleByte = source.utf8.count - "Third page title é😀\n".utf8.count
        let target = try #require(try await service.previewTarget(path: "main.typ", byteOffset: titleByte))
        #expect(target.page == 3)
        #expect(target.x > 0 && target.y > 0)
        // The cursor in the middle of the title's text is the same line.
        let inside = try #require(try await service.previewTarget(path: "main.typ", byteOffset: titleByte + 6))
        #expect(inside.page == 3)
        // A comment is not in the preview.
        let commentByte = source.utf8.count - (comment + "= Third page title é😀\n").utf8.count + 4
        #expect(try await service.previewTarget(path: "main.typ", byteOffset: commentByte) == nil)
        // A file the world does not have, and an offset inside a multi-byte character, lead nowhere.
        #expect(try await service.previewTarget(path: "missing.typ", byteOffset: 0) == nil)
        #expect(try await service.previewTarget(path: "main.typ", byteOffset: source.utf8.count - 3) == nil)
        await service.shutdownAndWait()
        #expect(try await service.previewTarget(path: "main.typ", byteOffset: titleByte) == nil, "a closed service answers nothing")
    }

    /// T5.4 with the real core: the PDF of the text as it is now, plain and as PDF/A, and none for a document with errors.
    @Test func theRealCoreExportsPlainAndArchivalPDFsAndNoneForErrors() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("glossa-typstcore-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = "#set page(width: 10cm, height: 6cm, margin: 1cm)\n"
        try (page + "On disk\n").write(to: folder.appendingPathComponent("main.typ"), atomically: true, encoding: .utf8)
        let engine = try TypstEngine()
        let counting = CountingWorld(try engine.makeWorld(root: folder, main: "main.typ"))
        let service = TypstCompileService(compiler: counting, config: TypstCompileServiceConfig(debounce: .milliseconds(40), slowThreshold: .seconds(30), evictAge: 10))

        let text = page + "= Unsaved title\n#pagebreak()\nSecond page\n"
        let plain = try await service.exportPDF(path: "main.typ", text: text, standard: .standard)
        #expect(plain.pageCount == 2, "the unsaved two-page text, not the file's one page")
        let plainPDF = try #require(plain.pdf)
        #expect(plainPDF.starts(with: Array("%PDF-".utf8)))
        #expect(!plainPDF.contains(Data("pdfaid".utf8)))

        for (standard, part) in [(TypstPDFStandard.pdfA2b, "2"), (.pdfA3b, "3"), (.pdfA4, "4")] {
            let archival = try await service.exportPDF(path: "main.typ", text: text, standard: standard)
            let data = try #require(archival.pdf, "\(standard.title): \(archival.diagnostics.map(\.message))")
            #expect(data.contains(Data("<pdfaid:part>\(part)</pdfaid:part>".utf8)), "\(standard.title) says what it is")
        }

        let broken = try await service.exportPDF(path: "main.typ", text: page + "#let x = (1,\n", standard: .pdfA2b)
        #expect(broken.pdf == nil)
        #expect(broken.hasErrors)
        await service.shutdownAndWait()
    }
}
