//
//  TypstCompileService.swift
//  Glossa
//
//  Decides *when* a project compiles. Typing produces a request per keystroke; compiling takes
//  tens to hundreds of milliseconds and cannot be interrupted, so the service makes sure the work
//  does not pile up:
//
//    - at most **one compilation runs** and at most **one waits**; a request that arrives while one
//      waits is folded into it, so a burst of any size costs at most two compilations;
//    - an **edit** waits for a quiet moment (the debounce, 250 ms by default) before it starts;
//      a save, a manual compile or a file-system change starts at once;
//    - every compilation carries a **generation**, a number that grows with each request, so a
//      result that arrives late can be told from a current one (`TypstCompileResult.isLatest`);
//    - a compilation that has been running too long is announced (`.slow`), because it cannot be stopped;
//    - after `shutdown()` nothing new starts, a running compilation finishes on its own thread
//      and its result is thrown away.
//
//  The compiling itself runs on a dedicated thread with a large stack, never on the main thread or in
//  the cooperative pool (it blocks for as long as the document takes).
//
//  There is one service per project. The unsaved text goes through it (`edit`, `setOverlay`) so that it
//  reaches the compiler in the order it was typed.
//

import Foundation
import TypstCore

/// What the service needs from a compiler. `TypstWorld` is one; tests use another, and a different
/// back end (ADR-T01's fallback) could be a third.
nonisolated protocol TypstCompiling: Sendable {
    func setMain(_ path: String) throws
    func setOverlay(path: String, text: String) throws
    func removeOverlay(path: String) throws
    func invalidate(path: String) throws
    func compile(generation: UInt64) throws -> TypstCompileOutput
    /// What can be typed at a byte offset of a file, from the text the compiler holds. Optional: a compiler
    /// that cannot offer completions says nothing.
    func completions(file: String, byteOffset: Int, explicit: Bool) throws -> TypstCompletions?
    /// Where a click on `page` of the last good preview (points from the page's top-left) came from. Optional: a
    /// compiler that cannot say, says nothing.
    func jump(fromClickOnPage page: Int, x: Double, y: Double) throws -> TypstJump?
    /// Where the text at byte `byteOffset` of `file` landed in the last good preview (page from 1, then points from the
    /// page's top-left), or nil when that is not a place the layout kept. Optional: a compiler that cannot say, says nothing.
    func previewTarget(file: String, byteOffset: Int) throws -> (page: Int, x: Double, y: Double)?
    /// Compiles the current text and makes its PDF as `standard`. Optional: a compiler that cannot, says so.
    func exportPDF(standard: TypstPDFStandard) throws -> TypstCompileOutput
}

nonisolated extension TypstCompiling {
    func completions(file: String, byteOffset: Int, explicit: Bool) throws -> TypstCompletions? { nil }
    func jump(fromClickOnPage page: Int, x: Double, y: Double) throws -> TypstJump? { nil }
    func previewTarget(file: String, byteOffset: Int) throws -> (page: Int, x: Double, y: Double)? { nil }
    func exportPDF(standard: TypstPDFStandard) throws -> TypstCompileOutput {
        throw TypstError.invalidArgument("this compiler cannot export a PDF")
    }
}

nonisolated extension TypstWorld: TypstCompiling {
    func exportPDF(standard: TypstPDFStandard) throws -> TypstCompileOutput {
        try exportPDF(standard: standard, generation: 0)
    }

    func previewTarget(file: String, byteOffset: Int) throws -> (page: Int, x: Double, y: Double)? {
        try previewPositions(file: file, byteOffset: byteOffset).first.map { ($0.page, $0.x, $0.y) }
    }
}

/// Why a compilation was asked for.
nonisolated enum TypstCompileReason: Sendable, Equatable {
    /// Text changed: waits for a quiet moment.
    case edit
    /// The user saved: starts at once.
    case save
    /// The user asked for it: starts at once.
    case manual
    /// A file changed on disk (already coalesced by the watcher): starts at once.
    case fileSystem

    /// Whether this reason starts a compilation without waiting.
    var isImmediate: Bool { self != .edit }
}

nonisolated struct TypstCompileServiceConfig: Sendable {
    /// How long an edit waits for the next one before compiling. Preferences offer 100–1000 ms.
    var debounce: Duration
    /// After this long a running compilation is announced with `.slow`.
    var slowThreshold: Duration
    /// After each compilation the compiler's memoization cache is trimmed to this many compilations of
    /// age (`TypstEngine.evict`). Nil leaves the cache alone.
    var evictAge: Int?

    init(debounce: Duration = .milliseconds(250), slowThreshold: Duration = .seconds(3), evictAge: Int? = 10) {
        self.debounce = debounce
        self.slowThreshold = slowThreshold
        self.evictAge = evictAge
    }
}

/// The outcome of one compilation.
nonisolated struct TypstCompileResult: Sendable {
    /// The generation it compiled: every request up to this number is reflected in it.
    let generation: UInt64
    /// The strongest reason among the requests it answers (anything but an edit wins).
    let reason: TypstCompileReason
    /// What was produced, or nil if the call itself failed (see `error`). A document with errors is
    /// still an output, with diagnostics.
    let output: TypstCompileOutput?
    let error: TypstError?
    /// True when no request came after this one started, so the result is up to date. When false, a
    /// newer compilation is coming and this one's preview and diagnostics are already stale.
    let isLatest: Bool
}

nonisolated enum TypstCompileEvent: Sendable {
    case started(generation: UInt64)
    /// The running compilation has gone past the slow threshold.
    case slow(generation: UInt64)
    case finished(TypstCompileResult)
}

actor TypstCompileService {
    /// Everything that happens, in order. Read it from one place; ends after `shutdown()`.
    nonisolated let events: AsyncStream<TypstCompileEvent>

    private let continuation: AsyncStream<TypstCompileEvent>.Continuation
    private let compiler: any TypstCompiling
    private let config: TypstCompileServiceConfig

    /// Grows by one per request.
    private var requested: UInt64 = 0
    private var pending = false
    private var pendingReason: TypstCompileReason = .edit
    private var running = false
    private var closed = false

    private var debounceTask: Task<Void, Never>?
    private var debounceToken: UInt64 = 0
    private var slowTask: Task<Void, Never>?
    private var runTask: Task<Void, Never>?

    init(compiler: any TypstCompiling, config: TypstCompileServiceConfig = TypstCompileServiceConfig()) {
        self.compiler = compiler
        self.config = config
        (events, continuation) = AsyncStream.makeStream(of: TypstCompileEvent.self, bufferingPolicy: .unbounded)
    }

    // MARK: Requests

    /// Asks for a compilation. Cheap: call it on every change.
    func request(_ reason: TypstCompileReason) {
        guard !closed else { return }
        requested += 1
        pending = true
        // An edit never weakens what is already waiting: a save that is queued stays a save.
        if reason.isImmediate || pendingReason == .edit { pendingReason = reason }
        if pendingReason.isImmediate {
            cancelDebounce()
            startRunIfPossible()
        } else {
            scheduleDebounce()
        }
    }

    /// Puts unsaved text into the project and asks for a compilation: the usual call on a keystroke.
    func edit(path: String, text: String) throws {
        guard !closed else { return }
        try compiler.setOverlay(path: path, text: text)
        request(.edit)
    }

    /// The options at `byteOffset` of `path`, with `text` as the file's unsaved text. Asking does not start a
    /// compilation (the keystroke that led here already asked for one). Runs where compiling does, with its
    /// deep stack, since resolving what a name stands for can recurse like an evaluation does.
    func completions(path: String, text: String, byteOffset: Int, explicit: Bool) async throws -> TypstCompletions? {
        guard !closed else { return nil }
        try compiler.setOverlay(path: path, text: text)
        let compiler = compiler
        return try await runOnLargeStackThread {
            Result { try compiler.completions(file: path, byteOffset: byteOffset, explicit: explicit) }
        }.get()
    }

    /// Where a click on `page` of the last good preview came from, or nil when it points at nothing (or the service
    /// is closed). Runs where compiling does, with its deep stack.
    func jump(page: Int, x: Double, y: Double) async throws -> TypstJump? {
        guard !closed else { return nil }
        let compiler = compiler
        return try await runOnLargeStackThread {
            Result { try compiler.jump(fromClickOnPage: page, x: x, y: y) }
        }.get()
    }

    /// Compiles `text` as the file `path` and makes its PDF as `standard`. Waits for a compilation that is running (it is
    /// the same world), and no other starts until this one is done; a request that came in meanwhile runs after it. The
    /// output is a compilation's: no PDF and the diagnostics for a document with errors.
    func exportPDF(path: String, text: String, standard: TypstPDFStandard) async throws -> TypstCompileOutput {
        guard !closed else { throw TypstError.state("the compiler has stopped") }
        try compiler.setOverlay(path: path, text: text)
        var waits = 0
        while running, waits < 400 {
            try? await Task.sleep(for: .milliseconds(50))
            waits += 1
        }
        guard !closed else { throw TypstError.state("the compiler has stopped") }
        guard !running else { throw TypstError.state("a compilation is taking too long") }
        running = true
        let compiler = compiler
        let outcome = await runOnLargeStackThread {
            Result { try compiler.exportPDF(standard: standard) }
        }
        running = false
        if !closed, pending, debounceTask == nil { startRunIfPossible() }
        return try outcome.get()
    }

    /// Where the text at byte `byteOffset` of `path` landed in the last good preview, or nil. Runs where compiling does.
    func previewTarget(path: String, byteOffset: Int) async throws -> (page: Int, x: Double, y: Double)? {
        guard !closed else { return nil }
        let compiler = compiler
        return try await runOnLargeStackThread {
            Result { try compiler.previewTarget(file: path, byteOffset: byteOffset) }
        }.get()
    }

    /// Replaces a file's contents in memory, without asking for a compilation.
    func setOverlay(path: String, text: String) throws {
        guard !closed else { return }
        try compiler.setOverlay(path: path, text: text)
    }

    func removeOverlay(path: String) throws {
        guard !closed else { return }
        try compiler.removeOverlay(path: path)
    }

    /// A file changed on disk: forget what was read from it. Follow with `request(.fileSystem)`.
    func invalidate(path: String) throws {
        guard !closed else { return }
        try compiler.invalidate(path: path)
    }

    func setMain(_ path: String) throws {
        guard !closed else { return }
        try compiler.setMain(path)
    }

    /// Forgets a compilation that is waiting (including its debounce). One already running goes on:
    /// it cannot be stopped.
    func cancelPending() {
        pending = false
        cancelDebounce()
    }

    /// Whether a compilation is running or waiting.
    var isBusy: Bool { running || pending }

    /// The generation of the latest request (0 before any).
    var latestGeneration: UInt64 { requested }

    // MARK: Shutting down

    /// Stops the service now: nothing new starts and `events` ends. A compilation already running
    /// finishes on its own thread and its result is discarded. Does not wait for it.
    func shutdown() {
        closed = true
        pending = false
        cancelDebounce()
        slowTask?.cancel()
        slowTask = nil
        continuation.finish()
    }

    /// `shutdown()`, then waits until a running compilation has really finished.
    func shutdownAndWait() async {
        shutdown()
        await runTask?.value
    }

    // MARK: Debounce

    private func cancelDebounce() {
        debounceToken &+= 1
        debounceTask?.cancel()
        debounceTask = nil
    }

    private func scheduleDebounce() {
        cancelDebounce()
        let token = debounceToken
        let delay = config.debounce
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.debounceElapsed(token)
        }
    }

    private func debounceElapsed(_ token: UInt64) {
        // A newer edit restarted the wait, or the request was cancelled: this is a stale wake-up.
        guard token == debounceToken else { return }
        debounceTask = nil
        startRunIfPossible()
    }

    // MARK: Running

    private func startRunIfPossible() {
        guard !closed, !running, pending else { return }
        pending = false
        running = true
        let generation = requested
        let reason = pendingReason
        pendingReason = .edit
        let compiler = compiler

        continuation.yield(.started(generation: generation))
        slowTask = Task { [weak self, threshold = config.slowThreshold] in
            try? await Task.sleep(for: threshold)
            guard !Task.isCancelled else { return }
            await self?.reportSlow(generation)
        }
        runTask = Task { [weak self] in
            let outcome: Result<TypstCompileOutput, TypstError> = await runOnLargeStackThread {
                do {
                    return .success(try compiler.compile(generation: generation))
                } catch let error as TypstError {
                    return .failure(error)
                } catch {
                    return .failure(.malformedReply("\(error)"))
                }
            }
            await self?.finish(generation: generation, reason: reason, outcome: outcome)
        }
    }

    private func reportSlow(_ generation: UInt64) {
        guard running, !closed else { return }
        continuation.yield(.slow(generation: generation))
    }

    private func finish(generation: UInt64, reason: TypstCompileReason, outcome: Result<TypstCompileOutput, TypstError>) {
        running = false
        slowTask?.cancel()
        slowTask = nil
        // The compilation is read-only, so throwing its result away is always safe.
        guard !closed else { return }
        if let age = config.evictAge { TypstEngine.evict(maxAge: age) }

        let output: TypstCompileOutput?
        let error: TypstError?
        switch outcome {
        case .success(let value): (output, error) = (value, nil)
        case .failure(let failure): (output, error) = (nil, failure)
        }
        continuation.yield(.finished(TypstCompileResult(
            generation: generation, reason: reason, output: output, error: error, isLatest: requested == generation
        )))

        // A request that came in while this ran is waiting; if an edit's quiet period is still
        // running, it starts the compilation when it ends.
        if pending, debounceTask == nil { startRunIfPossible() }
    }
}

/// Runs blocking `work` on its own thread with a large stack and resumes with its value. The cooperative
/// pool is never blocked and the main thread never waits.
private nonisolated func runOnLargeStackThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        let thread = Thread { continuation.resume(returning: work()) }
        thread.stackSize = 16 << 20
        thread.qualityOfService = .userInitiated
        thread.name = "glossa.typst.compile"
        thread.start()
    }
}
