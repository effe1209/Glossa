//
//  TypstCompilationDriver.swift
//  Glossa
//
//  Connects one Typst tab to the compiler: its text goes in as an overlay, `TypstCompileService`
//  decides when to compile, and each result goes to the preview and the diagnostics. Nothing is created
//  until the first request (the engine reads every font once, so it is made off the main thread, once
//  for the app).
//
//  Text and requests travel one stream, in the order they happened, so a Save is never compiled against
//  text older than what was typed before it.
//

import Foundation
import os.log
import TypstCore

/// Where a project lives: its folder, and the main file inside it.
struct TypstProjectLocation: Equatable, Sendable {
    var root: URL
    var main: String
}

/// The `TypstEngine`s of the app. Creating one reads every font file, so it happens off the main thread and once: the default
/// engine (the embedded fonts and the packages folders) is shared by every project, and a project with a `fonts` folder gets an
/// engine that has those fonts too, kept while the folder stays as it is (a few at a time: each holds its fonts). A change of
/// the package settings makes new engines: the engine fixes where packages come from and whether they are downloaded.
actor TypstEngineProvider {
    static let shared = TypstEngineProvider()
    static let keptProjectEngines = 3

    private var defaultKey: String?
    private var defaultTask: Task<TypstEngine, Error>?
    private var projectTasks: [String: Task<TypstEngine, Error>] = [:]
    private var order: [String] = []

    private static func config(_ environment: TypstPackageEnvironment, fonts: [URL]) -> TypstEngineConfig {
        TypstEngineConfig(fontDirectories: fonts, packageCacheDirectory: environment.cacheDirectory,
                          localPackagesDirectory: environment.cacheDirectory == nil ? nil : environment.localDirectory,
                          allowsNetwork: environment.cacheDirectory != nil && environment.allowsNetwork)
    }

    func engine(environment: TypstPackageEnvironment = .none, userFonts: TypstUserFonts = .none) async throws -> TypstEngine {
        let key = environment.key + "\n" + userFonts.signature
        if defaultKey != key { defaultKey = key; defaultTask = nil }
        if defaultTask == nil {
            defaultTask = Task.detached(priority: .userInitiated) { try TypstEngine(config: Self.config(environment, fonts: userFonts.folders)) }
        }
        do { return try await defaultTask!.value } catch { defaultTask = nil; throw error }
    }

    /// The engine for a project at `root`: with its `fonts` folder when it has one.
    func engine(forProjectAt root: URL, environment: TypstPackageEnvironment = .none, userFonts: TypstUserFonts = .none) async throws -> TypstEngine {
        let located = await Task.detached(priority: .userInitiated) { () -> (URL, String)? in
            guard let folder = TypstProjectFonts.folder(in: root) else { return nil }
            return (folder, TypstProjectFonts.signature(of: folder))
        }.value
        guard let (folder, signature) = located else { return try await engine(environment: environment, userFonts: userFonts) }
        let key = environment.key + "\n" + userFonts.signature + "\n" + folder.path + "\n" + signature
        if projectTasks[key] == nil {
            projectTasks[key] = Task.detached(priority: .userInitiated) { try TypstEngine(config: Self.config(environment, fonts: [folder] + userFonts.folders)) }
        }
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.keptProjectEngines { projectTasks[order.removeFirst()] = nil }
        do { return try await projectTasks[key]!.value } catch { projectTasks[key] = nil; order.removeAll { $0 == key }; throw error }
    }
}

@MainActor
final class TypstCompilationDriver {
    typealias CompilerFactory = @Sendable (TypstProjectLocation) async throws -> any TypstCompiling

    /// The compiler the app uses: the shared engine's world over the project folder.
    nonisolated static let defaultCompilerFactory: CompilerFactory = { location in
        let engine = try await TypstEngineProvider.shared.engine(forProjectAt: location.root, environment: .standard(), userFonts: TypstUserFontFolders.shared.fonts())
        return try engine.makeWorld(root: location.root, main: location.main)
    }

    /// The main file's name in the scratch folder an untitled buffer compiles in.
    nonisolated static let untitledMainFile = "untitled.typ"

    private enum Command {
        case text(path: String, text: String)
        case request(TypstCompileReason)
        /// Files changed on disk: what the compiler read from them is forgotten.
        case invalidate([String])
    }

    /// The document's own file (the main file of a project): what is compiled and exported.
    private let buffer: TypstBuffer
    /// The file being edited: the main file, or another file of the project. Completions, clicks in the preview and the cursor's
    /// place in it are about this one.
    var activeBuffer: TypstBuffer
    /// The project folder, when the tab is a project: the compiler's root, with the main file named from it.
    private var project: TypstProjectLocation?
    /// The other project files open, as (path from the root, text): sent to the compiler as overlays when it starts.
    var otherOverlays: () -> [(path: String, text: String)] = { [] }
    private let preview: TypstPreviewCoordinator
    private let diagnostics: TypstDiagnosticsStore
    private let makeCompiler: CompilerFactory
    private let config: TypstCompileServiceConfig
    private let setCompiling: (Bool) -> Void
    private let setDownloading: ([String]) -> Void
    private let packageEnvironment: () -> TypstPackageEnvironment
    private let evictCompilerCache: () -> Void
    private let logger = Logger(subsystem: "com.pageflow", category: "TypstCompilation")

    private var commands: AsyncStream<Command>.Continuation?
    private var runTasks: [Task<Void, Never>] = []
    private var service: TypstCompileService?
    private var scratch: URL?
    /// Grows with every start, so a start that was overtaken (stop, restart) does nothing.
    private var epoch = 0
    private var generationFallback = 0
    /// Each compiler counts its compilations from 1, and the preview and the problems list drop a result older than the one they
    /// show. A compiler made again (a fonts folder changed, the tab lost track of the disk) therefore numbers from where the last
    /// one stopped.
    private var generationBase = 0
    private var packageSettingsObservers: [NSObjectProtocol] = []
    private var latestGeneration = 0

    /// Whether compiling has begun for this tab.
    private(set) var hasStarted = false
    /// True after `stop()`: the tab is gone, nothing starts again.
    private var isStopped = false
    /// Why the compiler could not be made, when it could not.
    private(set) var failure: String?

    init(buffer: TypstBuffer, preview: TypstPreviewCoordinator, diagnostics: TypstDiagnosticsStore,
         makeCompiler: @escaping CompilerFactory = TypstCompilationDriver.defaultCompilerFactory,
         config: TypstCompileServiceConfig = TypstCompileServiceConfig(),
         evictCompilerCache: @escaping () -> Void = { TypstEngine.evict(maxAge: 0) },
         setCompiling: @escaping (Bool) -> Void,
         setDownloading: @escaping ([String]) -> Void = { _ in },
         packageEnvironment: @escaping () -> TypstPackageEnvironment = { .standard() }) {
        self.evictCompilerCache = evictCompilerCache
        self.buffer = buffer
        self.activeBuffer = buffer
        self.preview = preview
        self.diagnostics = diagnostics
        self.makeCompiler = makeCompiler
        self.config = config
        self.setCompiling = setCompiling
        self.setDownloading = setDownloading
        self.packageEnvironment = packageEnvironment
        packageSettingsObservers = [TypstPackageEnvironment.changedNotification, TypstUserFontFolders.changedNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.packageSettingsChanged() }
            }
        }
    }

    /// Downloads were allowed or turned off, or a font folder was added or removed: the compiler is made again so that it follows, and what failed for want of a package is tried again.
    private func packageSettingsChanged() {
        guard hasStarted, !isStopped else { return }
        start(firstRequest: .manual)
    }

    // MARK: Requests

    /// Asks for a compilation, starting the compiler the first time.
    func request(_ reason: TypstCompileReason) {
        guard !isStopped else { return }
        // A compiler that could not be made is tried again on the next request.
        if !hasStarted || failure != nil {
            start(firstRequest: reason)
        } else {
            commands?.yield(.request(reason))
        }
    }

    /// The tab is a project: its folder is the compiler's root and `main` (from the root) the file compiled. Done before
    /// the first compilation; after it, the compiler is made again for the new root.
    func useProject(root: URL, main: String) {
        let place = TypstProjectLocation(root: root, main: main)
        guard project != place else { return }
        project = place
        if hasStarted { start(firstRequest: .manual) }
    }

    /// The text of the document's own file changed. Does nothing before the first request: the start sends the text as
    /// it is then.
    func textChanged(_ text: String) {
        fileChanged(path: location.main, text: text)
    }

    /// The text of the file at `path` (from the root) changed.
    func fileChanged(path: String, text: String) {
        guard hasStarted else { return }
        commands?.yield(.text(path: path, text: text))
    }

    /// Files of the project changed on disk (paths from the root): they are read again, and a compilation follows. Nil
    /// when the tab lost track of what changed: the compiler is made again, so nothing it read before is kept.
    func filesChangedOnDisk(_ paths: [String]?) {
        guard hasStarted else { return }
        if let paths { commands?.yield(.invalidate(paths)) } else { start(firstRequest: .fileSystem) }
    }

    /// The path of the file being edited, from the compiler's root.
    var activePath: String {
        guard let project, let url = activeBuffer.url else { return location.main }
        return Self.path(of: url, under: project.root) ?? location.main
    }

    /// `url` as a path from `root` with `/` between folders, when it lies inside it (links resolved).
    nonisolated static func path(of url: URL, under root: URL) -> String? {
        let target = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let base = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard target.count > base.count, Array(target.prefix(base.count)) == base else { return nil }
        return target[base.count...].joined(separator: "/")
    }

    /// The options at `caret` (UTF-16 units) of `text`, which is also what the compiler now holds of the file.
    /// Nil when there is nothing to offer, the compiler is not running, or the caret is not a position of the text.
    func completions(text: String, caret: Int, explicit: Bool) async -> TypstCompletionResult? {
        guard hasStarted, failure == nil, let service else { return nil }
        let offsets = TextOffsets(text)
        guard let byte = offsets.byteOffset(forUTF16: caret) else { return nil }
        let found: TypstCompletions?
        do {
            found = try await service.completions(path: activePath, text: text, byteOffset: byte, explicit: explicit)
        } catch {
            return nil
        }
        guard let found, let from = offsets.utf16Offset(forByte: found.fromByteOffset) else { return nil }
        return TypstCompletionResult(from: from, items: found.items.map {
            TypstCompletionItem(kind: $0.kind, label: $0.label, apply: $0.apply, detail: $0.detail, symbol: $0.symbol)
        })
    }

    /// Where in the source a click on `page` (from 1) of the preview, at (`x`, `y`) points from the page's top-left, came
    /// from: the range the source should select (UTF-16 units of the buffer's text now), or nil when it points at
    /// nothing, at another file, or at a link. The compiler answers for the last good preview, resolved against the
    /// text as it is now: exact for text the edits did not touch.
    func sourceRange(page: Int, x: Double, y: Double) async -> Range<Int>? {
        guard let place = await sourcePlace(page: page, x: x, y: y), place.file == activePath else { return nil }
        let text = activeBuffer.text
        guard let offset = TextOffsets(text).utf16Offset(forByte: place.byteOffset) else { return nil }
        return TypstSourceJump.range(in: text, offset: offset)
    }

    /// The file (from the root) and byte offset a click on the preview came from, in any file of the project.
    func sourcePlace(page: Int, x: Double, y: Double) async -> (file: String, byteOffset: Int)? {
        guard hasStarted, failure == nil, let service else { return nil }
        let jump: TypstJump?
        do {
            jump = try await service.jump(page: page, x: x, y: y)
        } catch {
            return nil
        }
        guard case .source(let file, let package, let byteOffset)? = jump, package == nil else { return nil }
        return (file, byteOffset)
    }

    /// Where the cursor's text (`cursor`, UTF-16 units of the buffer) is in the preview: page from 1, then points from the
    /// page's top-left. Where the cursor itself is not a place the layout kept (a blank line, a comment), the places
    /// near it are tried (`TypstPreviewReveal.candidateOffsets`). Nil when none is.
    func previewTarget(cursor: Int) async -> (page: Int, x: Double, y: Double)? {
        guard hasStarted, failure == nil, let service else { return nil }
        let text = activeBuffer.text
        let path = activePath
        let offsets = TextOffsets(text)
        for candidate in TypstPreviewReveal.candidateOffsets(in: text, cursor: cursor) {
            guard let byte = offsets.byteOffset(forUTF16: candidate) else { continue }
            if let target = try? await service.previewTarget(path: path, byteOffset: byte) { return target }
        }
        return nil
    }

    /// Compiles the buffer's text now and makes its PDF as `standard` (what Export PDF writes). Throws when the compiler
    /// is not running.
    func exportPDF(standard: TypstPDFStandard) async throws -> TypstCompileOutput {
        // After Save As the compiler is made again for the new folder: wait for it instead of failing.
        var waits = 0
        while hasStarted, failure == nil, service == nil, waits < 200 {
            try? await Task.sleep(for: .milliseconds(50))
            waits += 1
        }
        guard hasStarted, failure == nil, let service else { throw TypstError.state("the document has not been compiled yet") }
        return try await service.exportPDF(path: location.main, text: buffer.text, standard: standard)
    }

    /// The file was written: compile at once.
    func documentSaved() {
        guard hasStarted else { return }
        commands?.yield(.request(.save))
    }

    /// The file moved (Save As): the project folder changed, so the compiler is made again.
    func locationChanged() {
        guard hasStarted else { return }
        start(firstRequest: .save)
    }

    /// Drops what the compiler memoized across compilations. The next compile starts cold.
    func releaseCompilerCache() { evictCompilerCache() }

    /// Ends compiling for good. A compilation already running finishes on its own and is discarded.
    func stop() {
        isStopped = true
        packageSettingsObservers.forEach { NotificationCenter.default.removeObserver($0) }
        packageSettingsObservers = []
        stopRunning()
        hasStarted = false
        removeScratch()
    }

    // MARK: Starting

    private var location: TypstProjectLocation {
        if let project { return project }
        if let url = buffer.url {
            return TypstProjectLocation(root: url.deletingLastPathComponent(), main: url.lastPathComponent)
        }
        let folder = scratch ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("glossa-typst-\(UUID().uuidString)", isDirectory: true)
        if scratch == nil {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            scratch = folder
        }
        return TypstProjectLocation(root: folder, main: Self.untitledMainFile)
    }

    private func start(firstRequest: TypstCompileReason = .manual) {
        if hasStarted { stopRunning() }
        hasStarted = true
        failure = nil
        generationBase = max(latestGeneration, generationFallback)
        epoch += 1
        let mine = epoch
        let (stream, continuation) = AsyncStream.makeStream(of: Command.self, bufferingPolicy: .unbounded)
        commands = continuation
        let place = location
        if buffer.url != nil { removeScratch() }
        let factory = makeCompiler
        let config = config
        let initialText = buffer.text
        let others = otherOverlays()

        runTasks.append(Task { [weak self] in
            self?.setCompiling(true)
            let compiler: any TypstCompiling
            do {
                compiler = try await factory(place)
            } catch {
                guard let self, self.epoch == mine else { return }
                self.fail(error)
                return
            }
            guard let self, self.epoch == mine else { return }
            let service = TypstCompileService(compiler: compiler, config: config)
            self.service = service
            self.runTasks.append(Task { [weak self] in await self?.consume(service.events, epoch: mine) })
            try? await service.setOverlay(path: place.main, text: initialText)
            for other in others where other.path != place.main { try? await service.setOverlay(path: other.path, text: other.text) }
            self.runTasks.append(Task { [weak self] in
                for await command in stream {
                    guard let self, self.epoch == mine else { return }
                    switch command {
                    case .text(let path, let text): try? await service.edit(path: path, text: text)
                    case .request(let reason): await service.request(reason)
                    case .invalidate(let paths):
                        for path in paths { try? await service.invalidate(path: path) }
                        await service.request(.fileSystem)
                    }
                }
            })
            continuation.yield(.request(firstRequest))
        })
    }

    private func fail(_ error: Error) {
        logger.error("Typst compiler unavailable: \(error.localizedDescription)")
        failure = error.localizedDescription
        setDownloading([])
        setCompiling(false)
        generationFallback += 1
        preview.markFailed(errorCount: 0, generation: generationFallback)
    }

    // MARK: Results

    private func consume(_ events: AsyncStream<TypstCompileEvent>, epoch mine: Int) async {
        for await event in events {
            guard epoch == mine else { return }
            switch event {
            case .started:
                setCompiling(true)
                setDownloading(TypstPendingPackages.missing(
                    in: [buffer.text, activeBuffer.text] + otherOverlays().map(\.text), environment: packageEnvironment()))
            case .slow:
                break
            case .finished(let result):
                // A newer compilation is already on its way: its result will replace this one.
                guard result.isLatest else { continue }
                setDownloading([])
                setCompiling(false)
                await apply(result)
            }
        }
    }

    private func apply(_ result: TypstCompileResult) async {
        let generation = generationBase + Int(clamping: result.generation)
        latestGeneration = max(latestGeneration, generation)
        guard let output = result.output else {
            if let error = result.error { logger.error("Typst compile failed: \(error.localizedDescription)") }
            preview.markFailed(errorCount: 0, generation: generation)
            return
        }
        diagnostics.update(diagnostics: output.diagnostics, generation: UInt64(generation))
        if let pdf = output.pdf {
            await preview.show(pdf: pdf, generation: generation)
        } else {
            let errors = output.diagnostics.filter { $0.severity == .error }.count
            preview.markFailed(errorCount: errors, generation: generation)
        }
    }

    // MARK: Stopping

    private func stopRunning() {
        epoch += 1
        commands?.finish()
        commands = nil
        for task in runTasks { task.cancel() }
        runTasks = []
        if let service {
            self.service = nil
            Task.detached { await service.shutdownAndWait() }
        }
        setDownloading([])
        setCompiling(false)
    }

    private func removeScratch() {
        guard let folder = scratch else { return }
        scratch = nil
        try? FileManager.default.removeItem(at: folder)
    }
}
