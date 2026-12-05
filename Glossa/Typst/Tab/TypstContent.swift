//
//  TypstContent.swift
//  Glossa
//
//  The Typst tab's content backend, for a single `.typ` file: it owns the file's `TypstBuffer` and
//  the access to the file, and answers the `TabDocument` contract the session and the close/quit
//  lifecycle route through (dirty, Save/Save As, the quit-time save, restore bookmark, teardown).
//
//  Nothing here is wired to a tab yet: `TabContent` has no `.typst` case until the exhaustive
//  switches get one. The compile service, diagnostics store, preview and editor attach to this class
//  in later steps.
//
//  Saving: this content never asks the user anything. A file that was read with damaged UTF-8 would
//  be written with each bad byte as U+FFFD, so every save path here refuses until the host has asked
//  and called `confirmOverwriteOfDamagedBytes()`. The encoding-downgrade note ("saved as UTF-8") is
//  likewise the host's to show: `buffer.encodingWasDowngraded` says when.
//

import Foundation
import AppKit
import Observation
import os.log
import TypstCore

@MainActor
@Observable
final class TypstContent {
    /// The document's own file: the file of a single-file tab, the main file of a project. What the tab is saved, titled and
    /// recovered as.
    let buffer: TypstBuffer
    /// The files of a project open for editing, when the tab is a project (`attachProject`).
    private(set) var projectFiles: TypstProjectFiles?
    /// The file being edited: `buffer`, or another file of the project.
    var activeBuffer: TypstBuffer { projectFiles?.activeBuffer ?? buffer }
    /// The preview's last valid document and the view showing it. Lives with the content, so a view
    /// that is torn down and rebuilt finds it again.
    let preview = TypstPreviewCoordinator()
    /// The problems of the latest compilation. A single file: every diagnostic is read against the buffer.
    let diagnostics: TypstDiagnosticsStore
    /// Find and Replace over the source, behind the shared Find bar.
    let find: TypstFindDriver
    /// The place in the source the reader asked for by double-clicking (or ⌘-clicking) the preview: the tab selects it
    /// when `token` changes. Nil range before the first one.
    private(set) var sourceJump = TypstSourceJumpRequest(range: nil, token: 0)

    /// A click on `page` (from 1) of the preview, at (`x`, `y`) points from the page's top-left, asks the source
    /// to show where that came from.
    func jumpToSource(page: Int, x: Double, y: Double) {
        Task { [weak self] in
            guard let self, let compilation = self.compilation, let place = await compilation.sourcePlace(page: page, x: x, y: y) else { return }
            // A click that came from another file of the project opens it first.
            if place.file != compilation.activePath {
                guard self.projectFiles != nil, self.showFile(place.file) else { return }
            }
            let text = self.activeBuffer.text
            guard let offset = TextOffsets(text).utf16Offset(forByte: place.byteOffset) else { return }
            self.sourceJump = TypstSourceJumpRequest(range: TypstSourceJump.range(in: text, offset: offset), token: self.sourceJump.token + 1)
        }
    }

    /// Export on save: whether it is on and the format (set by the host from Settings), how to ask for the folder, and what
    /// the last export said.
    @ObservationIgnored var exportOnSavePolicy: () -> (enabled: Bool, standard: TypstPDFStandard) = { (false, .standard) }
    @ObservationIgnored var requestFolderAccess: ((URL) -> URL?)?
    var autoExportNotice = TypstAutoExportNotice(message: nil, token: 0)
    @ObservationIgnored private var hasToldAnExport = false

    @ObservationIgnored private(set) lazy var autoExporter = TypstAutoExporter(TypstAutoExporter.Seams(
        policy: { [weak self] in self?.exportOnSavePolicy() ?? (false, .standard) },
        compile: { [weak self] standard in
            guard let compilation = self?.compilation else { throw TypstError.state("the document has not been compiled yet") }
            return try await compilation.exportPDF(standard: standard)
        },
        requestFolderAccess: { [weak self] folder in
            guard let self else { return nil }
            return self.allowFolder(folder) { self.requestFolderAccess?($0) }
        },
        notify: { [weak self] event in self?.autoExported(event) }))

    /// The document was just saved: its PDF is written too, when the setting says so.
    private func exportAfterSave() {
        guard let url = buffer.url else { return }
        autoExporter.documentSaved(at: url)
    }

    private func autoExported(_ event: TypstAutoExporter.Event) {
        switch event {
        case .exported(let url):
            // Said the first time only: every later save would repeat it.
            guard !hasToldAnExport else { return }
            hasToldAnExport = true
            autoExportNotice = TypstAutoExportNotice(message: "Saved and exported “\(url.lastPathComponent)”.", token: autoExportNotice.token + 1)
        case .failed(let reason):
            autoExportNotice = TypstAutoExportNotice(message: "PDF not updated: \(reason).", token: autoExportNotice.token + 1)
        }
    }

    /// True while an export is being asked for or made: a second one waits for it.
    var isExportingPDF = false
    /// The last PDF written: the tab says so when `token` changes.
    var pdfExports = TypstPDFExportNotice(name: nil, standard: .standard, token: 0)

    /// Bumps when the reader asks to see the cursor's place in the preview: the tab shows the preview if it is hidden.
    private(set) var previewRequests = 0
    /// Bumps when a request found no place for the cursor's text in the preview.
    private(set) var previewMisses = 0

    /// Whether there is a preview to show a place in.
    var canShowInPreview: Bool { preview.document != nil }

    /// Scrolls the preview to where the text at the cursor landed, and marks it for a moment. A place that is not in the
    /// preview (the text compiled to nothing, or it has not compiled yet) is said by `previewMisses`.
    func showInPreview() {
        previewRequests += 1
        let cursor = activeBuffer.cursorOffset
        Task { [weak self] in
            guard let self else { return }
            if let target = await self.compilation?.previewTarget(cursor: cursor), self.preview.reveal(page: target.page, x: target.x, y: target.y) {
                return
            }
            self.previewMisses += 1
        }
    }

    /// Where menus and bars insert snippets: the source editor fills it while it is on screen.
    let snippets = TypstSnippetPort()
    /// Whether a snippet can be inserted now: the source editor must be showing.
    var canInsertSnippet: Bool { snippets.isAvailable }
    func insertSnippet(_ snippet: TypstSnippet) { snippets.send(snippet) }

    /// Whether a compilation is running.
    var isCompiling = false
    /// The packages the running compilation is fetching (see `TypstPendingPackages`); empty when it is not downloading.
    var downloadingPackages: [String] = []
    /// What "Compile now" does; nil leaves the button off.
    var compileHandler: (@MainActor () -> Void)?
    var canCompile: Bool { compileHandler != nil }

    /// Keeps the unsaved text in the recovery store; started by the host (`startRecovery`).
    @ObservationIgnored private(set) var recoverySession: TypstRecoverySession?

    /// Runs the compiler for this tab. Made with the content, started by `beginCompiling()`.
    @ObservationIgnored private(set) var compilation: TypstCompilationDriver?

    /// How the last compilation went, from what the tab holds.
    var status: TypstCompileStatus {
        TypstCompileStatus.make(isCompiling: isCompiling, downloading: downloadingPackages.count, preview: preview.state,
                                errorCount: diagnostics.errorCount, warningCount: diagnostics.warningCount)
    }

    func compileNow() { compileHandler?() }

    /// What the source underlines: the problems of the latest compilation that point into this
    /// document's own file (one inside another project file or a package is not in this text).
    var underlineSet: TypstUnderlineSet { underlineSet(forFile: projectFiles?.active) }

    /// The same for the column showing `file` (the project's second column has its own).
    func underlineSet(forFile file: String?) -> TypstUnderlineSet {
        let main = file ?? buffer.url?.lastPathComponent ?? TypstCompilationDriver.untitledMainFile
        let marks = diagnostics.items.compactMap { item -> TypstDiagnosticMark? in
            guard item.file == main, let range = item.utf16Range else { return nil }
            return TypstDiagnosticMark(range: range, isError: item.severity == .error)
        }
        return TypstUnderlineSet(generation: diagnostics.generation, marks: marks)
    }

    // MARK: Hidden tab

    /// A tab out of sight for a while, or a Mac short of memory: the preview's document and the
    /// compiler's cache go back. The text, the undo history and the PDF's bytes stay.
    func releaseHiddenMemory() {
        preview.releaseDocument()
        compilation?.releaseCompilerCache()
    }

    /// The tab is in front again.
    func resumeAfterHidden() { preview.resumeAfterRelease() }

    // MARK: View state

    /// Where the reader is, to remember it for this file. What cannot be read now (no preview shown
    /// yet) is taken from `previous`, so saving early never forgets a place.
    func captureViewState(layout: TypstTabLayout, previous: TypstViewState? = nil) -> TypstViewState {
        var state = TypstViewState(cursorOffset: buffer.cursorOffset, layout: layout.stateName)
        if let position = preview.capturePosition() {
            state.previewPage = position.page
            state.previewPoint = position.point
            state.previewScale = position.scale
            state.previewIsAutoScaling = position.isAutoScaling
        } else if let previous {
            state.previewPage = previous.previewPage
            state.previewPoint = previous.previewPoint
            state.previewScale = previous.previewScale
            state.previewIsAutoScaling = previous.previewIsAutoScaling
        }
        return state
    }

    /// Puts the cursor and the preview back where `state` says. The cursor is applied by the editor
    /// when it appears; the preview when its first document is shown.
    func restoreViewState(_ state: TypstViewState) {
        if let offset = state.cursorOffset, offset >= 0 { buffer.cursorOffset = offset }
        if let page = state.previewPage, let point = state.previewPoint,
           point.x.isFinite, point.y.isFinite, page >= 0 {
            let scale = state.previewScale.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
            preview.restore(TypstPreviewPosition(page: page, point: point, scale: scale,
                                                 isAutoScaling: state.previewIsAutoScaling ?? true))
        }
    }

    /// Starts compiling for this tab (the first time; later calls do nothing). Called when its view appears.
    func beginCompiling() {
        guard let compilation, !compilation.hasStarted else { return }
        compilation.request(.manual)
    }

    /// The access to the file (a security scope, when the open was scoped). Held for as long as the
    /// content lives, released by `cleanup()`.
    @ObservationIgnored private(set) var fileAccess: MarkdownFileAccess?
    /// The access the reader gave to the document's folder, so that pictures and the exported PDF can be written next to it (see
    /// `TypstImageInsertion` and `TypstAutoExporter`). Held for as long as the content lives, like `fileAccess`, and
    /// remembered between launches: the host gives it the store of grants (`configureFolderAccess`).
    @ObservationIgnored var folderAccess = TypstFolderAccessKeeper()

    /// The folder the app may write in for the document: the permission already held or remembered, else the one `ask`
    /// gets from the reader (and then holds and remembers). nil if the reader refuses.
    func allowFolder(_ folder: URL, ask: (URL) -> URL?) -> URL? {
        if let url = buffer.url, folderAccess.restore(for: url), let held = folderAccess.access?.folder { return held }
        guard let granted = ask(folder) else { return nil }
        folderAccess.adopt(granted)
        return granted
    }

    /// What to do when the tab goes away (set by the host): a project opened with this tab is closed with it. Runs once.
    @ObservationIgnored var onCleanup: (() -> Void)?

    /// Set by the host after the user agreed to overwrite a file that had damaged UTF-8 bytes.
    @ObservationIgnored private var overwriteOfDamagedBytesConfirmed = false

    @ObservationIgnored private let logger = Logger(subsystem: "com.pageflow", category: "TypstContent")

    /// A content for `buffer`, or for a new untitled one.
    init(buffer: TypstBuffer? = nil, fileAccess: MarkdownFileAccess? = nil,
         makeCompiler: @escaping TypstCompilationDriver.CompilerFactory = TypstCompilationDriver.defaultCompilerFactory,
         compileConfig: TypstCompileServiceConfig = TypstCompileServiceConfig(),
         evictCompilerCache: @escaping () -> Void = { TypstEngine.evict(maxAge: 0) },
         packageEnvironment: @escaping () -> TypstPackageEnvironment = { .standard() }) {
        let buffer = buffer ?? TypstBuffer()
        self.buffer = buffer
        self.fileAccess = fileAccess
        let owner = OwnerLink()
        diagnostics = TypstDiagnosticsStore { path in owner.content?.text(ofFile: path) }
        find = TypstFindDriver { owner.content?.activeBuffer.text ?? "" }
        let driver = TypstCompilationDriver(buffer: buffer, preview: preview, diagnostics: diagnostics,
                                            makeCompiler: makeCompiler, config: compileConfig,
                                            evictCompilerCache: evictCompilerCache,
                                            setCompiling: { [weak self] in self?.isCompiling = $0 },
                                            setDownloading: { [weak self] in self?.downloadingPackages = $0 },
                                            packageEnvironment: packageEnvironment)
        compilation = driver
        compileHandler = { [weak driver] in driver?.request(.manual) }
        preview.onSourceClick = { [weak self] page, x, y in self?.jumpToSource(page: page, x: x, y: y) }
        buffer.onTextChange = { [weak driver] in driver?.textChanged($0) }
        owner.content = self
    }

    /// Lets closures made before `self` is whole reach it afterwards.
    private final class OwnerLink {
        weak var content: TypstContent?
    }

    /// The text of the project file at `path` as it was compiled: the open buffer's, else what the disk holds. In a single
    /// file, the document's own.
    private func text(ofFile path: String) -> String? {
        guard let files = projectFiles else { return buffer.text }
        if let open = files.buffer(for: path) { return open.text }
        return (try? TypstBuffer.read(from: files.url(for: path)))?.text
    }

    // MARK: Project files

    /// The tab is a project folder: its folder is the compiler's root, `main` (from the root) the file compiled, and other
    /// files of the folder can be opened beside it.
    func attachProject(root: URL, main: String) {
        guard projectFiles == nil else { return }
        let files = TypstProjectFiles(root: root, main: main, mainBuffer: buffer)
        projectFiles = files
        compilation?.useProject(root: files.root, main: main)
        startWatching()
        compilation?.otherOverlays = { [weak files] in
            (files?.openBuffers ?? []).filter { $0.path != main }.map { ($0.path, $0.buffer.text) }
        }
    }

    // MARK: The folder on disk

    /// Bumps when something in the project folder changed on disk: the explorer reads its tree again.
    private(set) var folderChanges = 0
    /// The project's folder was deleted, renamed or unmounted while the tab was open.
    private(set) var folderIsGone = false
    /// Files reloaded because they changed on disk while holding no unsaved changes: the tab says so when `token` changes.
    var reloadNotice = TypstReloadNotice(names: [], token: 0)
    /// What the host does when a file changed on disk under unsaved edits, or was deleted. Nothing set: the reader's text is kept.
    @ObservationIgnored var diskConflictHandler: ((String, TypstBuffer, DiskConflict) -> Void)?
    @ObservationIgnored private var watcher: TypstFileWatcher?

    enum DiskConflict {
        /// The file on disk differs from what the buffer last saw, and the buffer has unsaved changes.
        case modified(TypstBuffer.Loaded)
        /// The file is gone.
        case missing
    }

    /// Starts watching the project folder (the first call only). A change on disk reaches the compiler, the open
    /// files and the explorer.
    private func startWatching() {
        guard watcher == nil, let files = projectFiles else { return }
        let made = TypstFileWatcher(root: files.root) { [weak self] batch in
            Task { @MainActor in await self?.folderChanged(batch) }
        }
        guard made.start() else { return }
        watcher = made
    }

    /// Catches up with a batch of changes on disk. Open files are looked at again: a clean one is reloaded, one with
    /// unsaved edits is handed to `diskConflictHandler`.
    func folderChanged(_ batch: TypstFileWatcher.Batch) async {
        if batch.rootGone {
            folderIsGone = true
            watcher?.stop()
            watcher = nil
            return
        }
        folderChanges += 1
        // A change in the fonts folder needs a new compiler: the fonts of an engine are fixed when it is made.
        let fontsChanged = batch.paths.contains(where: TypstProjectFonts.isFontsPath)
        compilation?.filesChangedOnDisk(batch.rescan || fontsChanged ? nil : batch.paths)
        await checkOpenFiles(batch.rescan ? nil : Set(batch.paths))
    }

    /// Looks at the open files (all, or those named) against the disk.
    func checkOpenFiles(_ paths: Set<String>?) async {
        guard let files = projectFiles else { return }
        var reloaded: [String] = []
        for (path, buffer) in files.openBuffers where paths?.contains(path) ?? true {
            guard let probe = buffer.diskProbe() else { continue }
            let observation = await Task.detached(priority: .userInitiated) { TypstBuffer.observe(probe) }.value
            // The file may have been closed, or saved, while the disk was read.
            guard files.buffer(for: path) === buffer else { continue }
            switch buffer.disposition(of: observation, for: probe) {
            case .none:
                break
            case .acknowledge(let date):
                buffer.acknowledgeDisk(date: date)
            case .reload(let loaded):
                buffer.reload(from: loaded)
                (path == files.main ? recoverySession : extraRecovery[path])?.checkpoint()
                reloaded.append(path)
            case .conflict(let loaded):
                diskConflictHandler?(path, buffer, .modified(loaded))
            case .missing:
                // A clean file that is gone just closes (the main one stays: the reader decides).
                if path != files.main, !buffer.isDirty {
                    discardFile(path)
                    reloaded.append(path)
                } else {
                    diskConflictHandler?(path, buffer, .missing)
                }
            }
        }
        if !reloaded.isEmpty { reloadNotice = TypstReloadNotice(names: reloaded, token: reloadNotice.token + 1) }
    }

    /// Opens the project file at `path` (reading it if it is not open) and makes it the one being edited. False, and nothing
    /// changes, when it cannot be opened (see `TypstProjectFiles.OpenFailure`; `openFailure` says which).
    @discardableResult
    func showFile(_ path: String) -> Bool {
        guard let files = projectFiles else { return false }
        switch files.open(path, onOpen: { [weak self] path, buffer in self?.wire(buffer, path: path) }) {
        case .failure(let failure):
            openFailure = failure
            return false
        case .success:
            files.activate(path)
            compilation?.activeBuffer = files.activeBuffer
            return true
        }
    }

    /// Goes to the file `step` tabs away (a negative step goes back), round the ends. False without a project.
    @discardableResult
    func cycleFile(by step: Int) -> Bool {
        guard let files = projectFiles, files.order.count > 1 else { return false }
        files.activate(files.neighbor(by: step))
        compilation?.activeBuffer = files.activeBuffer
        return true
    }

    /// The reader went into the first or the second column: it becomes the active one, and the compiler follows its file.
    func focusColumn(second: Bool) {
        guard let files = projectFiles else { return }
        files.focus(second: second)
        compilation?.activeBuffer = files.activeBuffer
    }

    /// Why the last `showFile` failed.
    private(set) var openFailure: TypstProjectFiles.OpenFailure?

    /// Closes the project file at `path` unless it has unsaved changes or is the main file. Returns whether it closed.
    @discardableResult
    func closeFile(_ path: String) -> Bool {
        guard let files = projectFiles, files.close(path) else { return false }
        extraRecovery.removeValue(forKey: path)?.retire()
        compilation?.activeBuffer = files.activeBuffer
        return true
    }

    /// Closes the file and loses its unsaved changes (the reader chose to).
    func discardFile(_ path: String) {
        guard let files = projectFiles else { return }
        files.discard(path)
        extraRecovery.removeValue(forKey: path)?.retire()
        compilation?.activeBuffer = files.activeBuffer
    }

    /// A project file was just read: its edits go to the compiler, and its unsaved text is kept for recovery.
    private func wire(_ buffer: TypstBuffer, path: String) {
        buffer.onTextChange = { [weak compilation] in compilation?.fileChanged(path: path, text: $0) }
        if let recoveryStore { extraRecovery[path] = TypstRecoverySession(buffer: buffer, store: recoveryStore) }
    }

    @ObservationIgnored private var recoveryStore: TypstRecoveryStore?
    @ObservationIgnored private var extraRecovery: [String: TypstRecoverySession] = [:]

    /// Opens `url`. When `isSecurityScoped`, the scope is held until `cleanup()`; if reading fails the
    /// scope is released again.
    convenience init(contentsOf url: URL, isSecurityScoped: Bool = false) throws {
        let access = MarkdownFileAccess(url: url, requestSecurityScope: isSecurityScoped)
        self.init(buffer: try TypstBuffer(contentsOf: url), fileAccess: access)
    }

    /// Starts keeping this tab's unsaved text in `store`. The host does it for the tabs it makes; a content
    /// made in a test has none.
    func startRecovery(store: TypstRecoveryStore, interval: Duration = .seconds(2)) {
        guard recoverySession == nil else { return }
        recoveryStore = store
        recoverySession = TypstRecoverySession(buffer: buffer, store: store, interval: interval)
    }

    // MARK: Saving rules

    /// A file read with damaged UTF-8 and not yet confirmed for overwrite: writing now would replace
    /// the bad bytes with U+FFFD without the user knowing.
    var isAwaitingOverwriteConfirmation: Bool {
        buffer.needsOverwriteConfirmation && !overwriteOfDamagedBytesConfirmed
    }

    /// The user agreed to overwrite the damaged bytes; saves may now write.
    func confirmOverwriteOfDamagedBytes() { overwriteOfDamagedBytesConfirmed = true }

    /// Whether a write to the file's own location may happen now.
    private var canWriteInPlace: Bool { buffer.url != nil && !isAwaitingOverwriteConfirmation }

    // MARK: Teardown

    /// Releases the access to the file. The text stays readable; nothing more can be written to a
    /// scoped location after this.
    func cleanup() {
        // What was tied to this tab's life (a project folder opened with it) lets go first.
        let ended = onCleanup
        onCleanup = nil
        ended?()
        recoverySession?.retire()
        for session in extraRecovery.values { session.retire() }
        extraRecovery = [:]
        watcher?.stop()
        watcher = nil
        autoExporter.stop()
        compilation?.stop()
        fileAccess = nil
        folderAccess.release()
    }
}

// MARK: - TabDocument

extension TypstContent: TabDocument {
    var undoManager: UndoManager { activeBuffer.undo.manager }
    var undoAvailability: UndoAvailability { activeBuffer.undo.availability }

    var restoreBookmark: Data? { fileAccess?.securityScopedBookmark }

    var hasContent: Bool { buffer.url != nil || !buffer.text.isEmpty }

    /// True only for an untouched placeholder: no file and no edits. A file-backed tab is never reused
    /// silently, clean or not.
    var canReplaceWithoutPrompt: Bool { buffer.url == nil && !buffer.isDirty }

    var canSave: Bool { true }
    /// A project is saved where it is: Save As would move one file out from under the others.
    var canSaveAs: Bool { projectFiles == nil }

    var isDirty: Bool { buffer.isDirty || projectFiles?.dirtyPaths.isEmpty == false }

    /// What the source editor asks while typing; nil until compiling can be done for this tab.
    var completionProvider: TypstCompletionProvider {
        { [weak self] text, caret, explicit in
            // Inside the quotes of include, image and the like the options are the project's files.
            if let paths = self?.pathCompletions(text: text, caret: caret) { return paths }
            return await self?.compilation?.completions(text: text, caret: caret, explicit: explicit)
        }
    }

    /// The files to offer where a path is being typed: those of the project (or, for a single file, of its folder), read
    /// from the folder of the file being edited or from the root. Nil where no path is being typed or none matches.
    func pathCompletions(text: String, caret: Int) -> TypstCompletionResult? {
        let root: URL
        let directory: String
        if let files = projectFiles {
            root = files.root
            directory = (files.active as NSString).deletingLastPathComponent
        } else if let url = buffer.url {
            root = url.deletingLastPathComponent()
            directory = ""
        } else {
            return nil
        }
        let outcome = TypstPathCompletions.outcome(text: text, caret: caret, directory: directory) { folder in
            let url = folder.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return names.filter { !$0.hasPrefix(".") }.map { name in
                var isDirectory: ObjCBool = false
                FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &isDirectory)
                return TypstPathCompletions.Entry(name: name, isFolder: isDirectory.boolValue)
            }
        }
        if case .options(let result) = outcome { return result }
        return nil
    }

    /// The file name without its extension, as Markdown shows it in prompts.
    var documentTitle: String { buffer.url?.deletingPathExtension().lastPathComponent ?? "Untitled" }

    var needsSaveAs: Bool { buffer.needsSaveAs }

    /// Saves to the file's own location. True when the file is up to date afterwards (a clean buffer
    /// writes nothing); false for an untitled buffer, a file still awaiting the overwrite
    /// confirmation, or a failed write.
    @discardableResult
    func saveSync() -> Bool {
        guard canWriteInPlace else { return false }
        let wroteOthers = saveOtherFiles()
        // Saving a document that has not changed still refreshes its PDF, when that is on: the command was given.
        guard buffer.isDirty else {
            if wroteOthers != nil { compilation?.documentSaved() }
            exportAfterSave()
            return wroteOthers != false
        }
        do {
            try buffer.save()
            compilation?.documentSaved()
            recoverySession?.checkpoint()
            exportAfterSave()
            return wroteOthers != false
        } catch {
            logger.error("Typst save failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Writes the other project files that have unsaved changes. nil when there was nothing to write, else whether every one
    /// was written.
    private func saveOtherFiles() -> Bool? {
        guard let files = projectFiles else { return nil }
        var result: Bool?
        for (path, other) in files.openBuffers where path != files.main && other.isDirty {
            guard !other.needsOverwriteConfirmation else { result = false; continue }
            do {
                try other.save()
                extraRecovery[path]?.checkpoint()
                result = result ?? true
            } catch {
                logger.error("Typst save of \(path) failed: \(error.localizedDescription)")
                result = false
            }
        }
        return result
    }

    func saveAsSync(to url: URL, isSecurityScoped: Bool) -> Bool {
        guard !isAwaitingOverwriteConfirmation else { return false }
        // The new location's scope is taken before writing and kept only if the write worked.
        let access = MarkdownFileAccess(url: url, requestSecurityScope: isSecurityScoped)
        do {
            try buffer.save(to: url)
        } catch {
            logger.error("Typst save as failed: \(error.localizedDescription)")
            return false
        }
        fileAccess = access
        compilation?.locationChanged()
        recoverySession?.checkpoint()
        // The new folder may be one the reader allowed before: no panel for it.
        folderAccess.restore(for: url)
        exportAfterSave()
        return true
    }

    // Saves here are synchronous, so nothing is ever admitted and left pending.
    func finishPendingWrites() {}
    func finishPendingWritesInBackground() async {}
    var hasPendingWrites: Bool { false }

    /// The close/quit save, with the physical write off the main actor. True only when the buffer was
    /// written and is clean. Never writes for an untitled buffer or one awaiting the overwrite
    /// confirmation (the host asks first), and stops if approval is withdrawn.
    func saveForQuitInBackground(context: QuitSaveContext, whileApproved: @escaping () -> Bool) async -> Bool {
        guard context.owner() != nil, whileApproved(), canWriteInPlace else { return false }
        if let files = projectFiles {
            for (path, other) in files.openBuffers where path != files.main && other.isDirty {
                guard whileApproved(), !other.needsOverwriteConfirmation, let plan = other.makeSavePlan() else { return false }
                let outcome = await Task.detached { Result { try TypstFileWriter.save(plan) } }.value
                guard case .success(let result) = outcome else { return false }
                other.didSave(result)
                extraRecovery[path]?.checkpoint()
            }
        }
        guard buffer.isDirty else { return !isDirty }
        guard let plan = buffer.makeSavePlan() else { return false }
        let outcome = await Task.detached { Result { try TypstFileWriter.save(plan) } }.value
        switch outcome {
        case .success(let result):
            buffer.didSave(result)
            compilation?.documentSaved()
            recoverySession?.checkpoint()
            return !isDirty
        case .failure(let error):
            logger.error("Typst quit save failed: \(error.localizedDescription)")
            if whileApproved(), let owner = context.owner() {
                context.reveal()
                owner.postTransientToast("Save failed. \(error.localizedDescription)")
            }
            return false
        }
    }

    /// Typst has no annotation responder.
    func ownsAnnotationResponder(_ responder: NSResponder?) -> Bool { false }

    // The view position is kept elsewhere once the editor and preview exist; for now there is none.
    func captureViewSnapshot() {}
    func restoreViewSnapshot() {}
    func clearSearchSnapshot() {}
}

/// Files that were reloaded after changing on disk, for the toast.
struct TypstReloadNotice: Equatable {
    var names: [String]
    var token: Int
}

/// A PDF that Export PDF has just written, for the toast.
struct TypstPDFExportNotice: Equatable {
    var name: String?
    var standard: TypstPDFStandard
    var token: Int
}

/// What the last export on save said, for the toast.
struct TypstAutoExportNotice: Equatable {
    var message: String?
    var token: Int
}
