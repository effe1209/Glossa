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
    let buffer: TypstBuffer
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
            guard let self, let range = await self.compilation?.sourceRange(page: page, x: x, y: y) else { return }
            self.sourceJump = TypstSourceJumpRequest(range: range, token: self.sourceJump.token + 1)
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
        let cursor = buffer.cursorOffset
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
    /// What "Compile now" does; nil leaves the button off.
    var compileHandler: (@MainActor () -> Void)?
    var canCompile: Bool { compileHandler != nil }

    /// Keeps the unsaved text in the recovery store; started by the host (`startRecovery`).
    @ObservationIgnored private(set) var recoverySession: TypstRecoverySession?

    /// Runs the compiler for this tab. Made with the content, started by `beginCompiling()`.
    @ObservationIgnored private(set) var compilation: TypstCompilationDriver?

    /// How the last compilation went, from what the tab holds.
    var status: TypstCompileStatus {
        TypstCompileStatus.make(isCompiling: isCompiling, preview: preview.state,
                                errorCount: diagnostics.errorCount, warningCount: diagnostics.warningCount)
    }

    func compileNow() { compileHandler?() }

    /// What the source underlines: the problems of the latest compilation that point into this
    /// document's own file (one inside another project file or a package is not in this text).
    var underlineSet: TypstUnderlineSet {
        let main = buffer.url?.lastPathComponent ?? TypstCompilationDriver.untitledMainFile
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
         evictCompilerCache: @escaping () -> Void = { TypstEngine.evict(maxAge: 0) }) {
        let buffer = buffer ?? TypstBuffer()
        self.buffer = buffer
        self.fileAccess = fileAccess
        diagnostics = TypstDiagnosticsStore { [weak buffer] _ in buffer?.text }
        find = TypstFindDriver { [weak buffer] in buffer?.text ?? "" }
        let driver = TypstCompilationDriver(buffer: buffer, preview: preview, diagnostics: diagnostics,
                                            makeCompiler: makeCompiler, config: compileConfig,
                                            evictCompilerCache: evictCompilerCache,
                                            setCompiling: { [weak self] in self?.isCompiling = $0 })
        compilation = driver
        compileHandler = { [weak driver] in driver?.request(.manual) }
        preview.onSourceClick = { [weak self] page, x, y in self?.jumpToSource(page: page, x: x, y: y) }
        buffer.onTextChange = { [weak driver] in driver?.textChanged($0) }
    }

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
        autoExporter.stop()
        compilation?.stop()
        fileAccess = nil
        folderAccess.release()
    }
}

// MARK: - TabDocument

extension TypstContent: TabDocument {
    var undoManager: UndoManager { buffer.undo.manager }
    var undoAvailability: UndoAvailability { buffer.undo.availability }

    var restoreBookmark: Data? { fileAccess?.securityScopedBookmark }

    var hasContent: Bool { buffer.url != nil || !buffer.text.isEmpty }

    /// True only for an untouched placeholder: no file and no edits. A file-backed tab is never reused
    /// silently, clean or not.
    var canReplaceWithoutPrompt: Bool { buffer.url == nil && !buffer.isDirty }

    var canSave: Bool { true }
    var canSaveAs: Bool { true }

    var isDirty: Bool { buffer.isDirty }

    /// What the source editor asks while typing; nil until compiling can be done for this tab.
    var completionProvider: TypstCompletionProvider {
        { [weak self] text, caret, explicit in
            await self?.compilation?.completions(text: text, caret: caret, explicit: explicit)
        }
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
        // Saving a document that has not changed still refreshes its PDF, when that is on: the command was given.
        guard buffer.isDirty else { exportAfterSave(); return true }
        do {
            try buffer.save()
            compilation?.documentSaved()
            recoverySession?.checkpoint()
            exportAfterSave()
            return true
        } catch {
            logger.error("Typst save failed: \(error.localizedDescription)")
            return false
        }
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
        guard buffer.isDirty else { return true }
        guard let plan = buffer.makeSavePlan() else { return false }
        let outcome = await Task.detached { Result { try TypstFileWriter.save(plan) } }.value
        switch outcome {
        case .success(let result):
            buffer.didSave(result)
            compilation?.documentSaved()
            recoverySession?.checkpoint()
            return !buffer.isDirty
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
