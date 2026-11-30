// DEBUG-only Typst probe. Run a disposable app clone with GLOSSA_QA_TYPST=<scenario>,
// GLOSSA_QA_RUN_ID and GLOSSA_QA_OUTPUT_DIR; the bundle identifier must be `<id>.TypstQA.<runID>`.
// Scratch files only, in the clone's own temporary folder. It never touches a user folder.
//
// Scenarios: lifecycle (open → edit → compile → save → save as → close), newDocument, quit,
// stateWrite then stateRead (two launches of the same clone), restore (a saved session reopens a .typ).
#if DEBUG
import AppKit

@MainActor
enum TypstQA {
    static var isRequested: Bool { AppEnvironment.current.value("QA_TYPST") != nil }
    private static let scenarios = ["lifecycle", "newDocument", "quit", "stateWrite", "stateRead", "restore"]

    private struct Report: Encodable {
        let runID: String
        let bundleID: String
        let scenario: String
        let status: String
        let exitStatus: Int32
        let qualified: Bool
        let passed: Bool
        let preconditions: [String: Bool]
        let checks: [String: Bool]
        let metrics: [String: Double]
        let errors: [String]
    }

    /// What a scenario collects.
    private struct Run {
        var preconditions: [String: Bool] = [:]
        var checks: [String: Bool] = [:]
        var metrics: [String: Double] = [:]
        var errors: [String] = []

        func adding(error: String) -> Run {
            var copy = self
            copy.errors.append(error)
            return copy
        }
    }

    // MARK: Entry points

    /// Seeds the saved session before the ordinary launch restore reads it (the `restore` scenario only).
    static func prepareIfRequested(delegate: AppDelegate) {
        guard let scenario = AppEnvironment.current.value("QA_TYPST"), scenario == "restore" else { return }
        guard let directory = validatedDirectory(scenario: scenario) else { return }
        do {
            let url = directory.appendingPathComponent("restored.typ")
            try Data(restoredSource.utf8).write(to: url)
            let state = SessionRestoreState(windows: [
                WindowSessionState(tabs: [RestoreTab(path: url.glossaCanonicalDocumentURL.path, bookmark: nil)], activeIndex: 0)
            ])
            SessionRestoreStore.shared.save(state)
            guard SessionRestoreStore.shared.load() == state else {
                finish(scenario, Run(errors: ["The seeded session did not read back"]))
            }
        } catch {
            finish(scenario, Run(errors: ["Scratch setup failed: \(error)"]))
        }
    }

    static func startIfRequested(delegate: AppDelegate) {
        guard let scenario = AppEnvironment.current.value("QA_TYPST") else { return }
        Task { await run(scenario, delegate: delegate) }
    }

    private static let restoredSource = "= Restored\n\nThis tab came back from the saved session.\n"

    // MARK: Setup

    /// The scratch folder of this clone, or nil after reporting why the run is not allowed.
    private static func validatedDirectory(scenario: String) -> URL? {
        let env = AppEnvironment.current
        guard scenarios.contains(scenario), let runID = env.value("QA_RUN_ID"), !runID.isEmpty,
              [AppIdentity.bundleIdentifier, AppIdentity.legacyBundleIdentifier]
                  .contains(where: { Bundle.main.bundleIdentifier == $0 + ".TypstQA." + runID }),
              let output = env.value("QA_OUTPUT_DIR"), output.hasPrefix("/"),
              !TestEnvironment.isRunningTests, !QAReplay.isRequested, !WindowCloseQA.isRequested,
              !OpenDocumentQA.isRequested else {
            finish(scenario, Run(errors: ["A fresh TypstQA.<runID> clone, an absolute output directory and one valid scenario are required"]))
        }
        // The state scenarios share a folder across the two launches; the others get their own.
        let name = scenario.hasPrefix("state") ? "pageflow-typst-qa-state" : "pageflow-typst-qa-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func run(_ scenario: String, delegate: AppDelegate) async {
        guard let directory = validatedDirectory(scenario: scenario) else { return }
        QAPresentation.activateIfAllowed()
        var run = Run()
        switch scenario {
        case "restore": await restore(&run, delegate: delegate)
        default:
            let owner = TabManager()
            guard let window = delegate.createNewWindow(with: owner), await registered(window, owner: owner) else {
                finish(scenario, Run(errors: ["The scratch window did not register"]))
            }
            QAPresentation.show(window)
            run.preconditions["registeredWindow"] = WindowRegistry.shared.window(for: owner) === window
            run.preconditions["placeholderTab"] = owner.hasOnlyPlaceholderTab
            guard run.preconditions.values.allSatisfy({ $0 }) else {
                finish(scenario, run.adding(error: "The scratch window is not an empty placeholder"))
            }
            switch scenario {
            case "lifecycle": await lifecycle(&run, owner: owner, directory: directory)
            case "newDocument": await newDocument(&run, owner: owner, directory: directory)
            case "quit": await quit(&run, owner: owner, directory: directory)
            case "stateWrite": await stateWrite(&run, owner: owner, directory: directory)
            case "stateRead": await stateRead(&run, owner: owner, directory: directory)
            default: break
            }
        }
        if !scenario.hasPrefix("state") { try? FileManager.default.removeItem(at: directory) }
        finish(scenario, run)
    }

    // MARK: Documents

    private static func tenPageSource(_ extra: String = "") -> String {
        "= Ten pages\n" + (1...10).map { "#pagebreak()\nPage \($0) of the document.\n" }.joined() + extra
    }

    private static func prompt(_ decision: DocumentClosePrompt.Decision, saveTo url: URL? = nil,
                               typstCalls: Counter = Counter(), markdownCalls: Counter = Counter()) -> DocumentClosePrompt {
        DocumentClosePrompt(decide: { _ in decision },
                            saveURL: { _ in markdownCalls.count += 1; return url },
                            typstSaveURL: { _ in typstCalls.count += 1; return url })
    }

    private nonisolated final class Counter { nonisolated(unsafe) var count = 0; nonisolated init() {} }

    private static func disk(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    // MARK: lifecycle

    private static func lifecycle(_ run: inout Run, owner: TabManager, directory: URL) async {
        let url = directory.appendingPathComponent("doc.typ")
        let source = tenPageSource()
        do { try Data(source.utf8).write(to: url) } catch { run.errors.append("Scratch file: \(error)"); return }

        owner.openDocument(url: url, isSecurityScoped: false)
        guard let session = owner.activeSession, let content = session.content.typst else {
            run.checks["openedAsTypstTab"] = false
            return
        }
        run.checks["openedAsTypstTab"] = session.contentKind == .typst
        run.checks["oneTab"] = owner.tabs.count == 1
        run.checks["exactSource"] = content.buffer.text.utf16.elementsEqual(source.utf16)
        run.checks["cleanAfterOpen"] = !content.isDirty
        run.checks["tabTitleFromFile"] = owner.tabs.first?.title == "doc"
        run.checks["noOpenPanel"] = !NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible }

        // First compile.
        let startedCompile = Date()
        content.beginCompiling()
        let compiled = await waitUntil(60) { content.status == .upToDate && content.preview.pageCount >= 10 }
        run.metrics["firstCompileMilliseconds"] = Date().timeIntervalSince(startedCompile) * 1000
        run.checks["firstCompileGivesAPreview"] = compiled
        run.checks["previewHasTenPages"] = content.preview.pageCount >= 10
        run.checks["noDiagnosticsOnValidSource"] = content.diagnostics.errorCount == 0
        guard compiled else { return }

        // An error keeps the last valid preview and is reported on its line.
        let pagesBefore = content.preview.pageCount
        // The source ends in a newline, so the appended line is the one after its last: one per newline, plus one.
        let badLine = source.filter { $0 == "\n" }.count + 1
        content.buffer.replaceText(source + "#unknownfunction()\n")
        let failed = await waitUntil(30) { if case .failed = content.status { return true } else { return false } }
        run.checks["errorIsReported"] = failed && content.diagnostics.errorCount >= 1
        run.checks["errorOnItsLine"] = content.diagnostics.items.first?.line == badLine
        run.checks["lastValidPreviewKept"] = content.preview.pageCount == pagesBefore
            && content.preview.state == .outdated(errorCount: content.diagnostics.errorCount)

        // A fix updates the preview; how long it takes is measured against the 500 ms budget.
        let generation = content.preview.documentGeneration
        let edited = source + "Edited line.\n"
        let edit = Date()
        content.buffer.replaceText(edited)
        let updated = await waitUntil(30) {
            content.status == .upToDate && (content.preview.documentGeneration ?? 0) > (generation ?? 0)
        }
        let milliseconds = Date().timeIntervalSince(edit) * 1000
        run.metrics["editToPreviewMilliseconds"] = milliseconds
        run.checks["fixRestoresTheStatus"] = updated
        run.checks["editToPreviewWithin500ms"] = updated && milliseconds <= 500

        // Save.
        run.checks["dirtyAfterEdit"] = content.isDirty
        let saved = await owner.saveActiveDocument()
        if case .success = saved { run.checks["saveSucceeds"] = true } else { run.checks["saveSucceeds"] = false }
        run.checks["diskMatchesBufferAfterSave"] = disk(url) == Data(edited.utf8)
        run.checks["cleanAfterSave"] = !content.isDirty

        // Save As moves the tab to the new file and leaves the old one alone.
        let moved = directory.appendingPathComponent("doc2.typ")
        let afterMove = edited + "Moved line.\n"
        content.buffer.replaceText(afterMove)
        let savedAs = await owner.saveDocumentAs(session, to: moved, isSecurityScoped: false, expectedDocument: session.content.document)
        if case .success = savedAs { run.checks["saveAsSucceeds"] = true } else { run.checks["saveAsSucceeds"] = false }
        run.checks["saveAsFileExact"] = disk(moved) == Data(afterMove.utf8)
        run.checks["originalFileUntouchedBySaveAs"] = disk(url) == Data(edited.utf8)
        run.checks["tabFollowsTheNewFile"] = owner.tabs.first?.documentURL?.glossaCanonicalDocumentURL == moved.glossaCanonicalDocumentURL
            && owner.tabs.first?.title == "doc2"

        // Close: Cancel keeps the tab, Discard leaves the file, Save writes it.
        content.buffer.replaceText(afterMove + "Unsaved.\n")
        run.checks["cancelKeepsTheTab"] = owner.confirmDocumentClose(session, using: prompt(.cancel)) == false
            && owner.sessions[session.id] === session
        let discarded = owner.confirmDocumentClose(session, using: prompt(.discard))
        run.checks["discardClosesWithoutWriting"] = discarded && disk(moved) == Data(afterMove.utf8)
        let kept = afterMove + "Unsaved.\n"
        let saveAndClose = owner.confirmDocumentClose(session, using: prompt(.save))
        run.checks["saveOnCloseWritesTheFile"] = saveAndClose && disk(moved) == Data(kept.utf8) && !content.isDirty
        content.cleanup()
    }

    // MARK: newDocument

    private static func newDocument(_ run: inout Run, owner: TabManager, directory: URL) async {
        owner.newTypstDocument()
        guard let first = owner.activeSession, let content = first.content.typst else {
            run.checks["newDocumentIsATypstTab"] = false
            return
        }
        run.checks["newDocumentIsATypstTab"] = first.contentKind == .typst
        run.checks["placeholderWasReused"] = owner.tabs.count == 1
        run.checks["untitled"] = owner.tabs.first?.title == "Untitled" && content.buffer.url == nil
        run.checks["emptyAndClean"] = !content.isDirty && content.canReplaceWithoutPrompt && content.needsSaveAs
        owner.newTypstDocument()
        run.checks["secondDocumentAppends"] = owner.tabs.count == 2 && owner.tabs.last?.title == "Untitled 2"
            && owner.activeSession?.content.typst !== content

        // Typing makes it dirty; closing it with Save asks the Typst panel, not the Markdown one.
        guard let second = owner.activeSession, let secondContent = second.content.typst else { return }
        let target = directory.appendingPathComponent("created.typ")
        let text = "= Created\n\nFrom a new document.\n"
        secondContent.buffer.replaceText(text)
        run.checks["dirtyOnceTyped"] = secondContent.isDirty && !secondContent.canReplaceWithoutPrompt
        let typstPanel = Counter(), markdownPanel = Counter()
        let closed = owner.confirmDocumentClose(second, using: prompt(.save, saveTo: target, typstCalls: typstPanel, markdownCalls: markdownPanel))
        run.checks["savedOnClose"] = closed && disk(target) == Data(text.utf8)
        run.checks["typstPanelAskedNotMarkdownPanel"] = typstPanel.count == 1 && markdownPanel.count == 0
        run.checks["savedTabTookItsName"] = owner.tabs.contains { $0.documentURL?.glossaCanonicalDocumentURL == target.glossaCanonicalDocumentURL }

        // A cancelled panel cancels the close.
        owner.newTypstDocument()
        if let session = owner.activeSession, let c = session.content.typst {
            c.buffer.replaceText("x")
            let cancelled = owner.confirmDocumentClose(session, using: prompt(.save, saveTo: nil))
            run.checks["cancelledPanelKeepsTheDocument"] = cancelled == false && c.isDirty
        }
        owner.sessions.values.forEach { $0.content.typst?.cleanup() }
    }

    // MARK: quit

    private static func quit(_ run: inout Run, owner: TabManager, directory: URL) async {
        let url = directory.appendingPathComponent("quit.typ")
        do { try Data("= Quit\n".utf8).write(to: url) } catch { run.errors.append("Scratch file: \(error)"); return }
        owner.openDocument(url: url, isSecurityScoped: false)
        guard let fileSession = owner.activeSession, let fileContent = fileSession.content.typst else {
            run.checks["fileTabOpened"] = false
            return
        }
        let edited = "= Quit\n\nEdited before quitting.\n"
        fileContent.buffer.replaceText(edited)
        owner.newTypstDocument()
        guard let untitled = owner.activeSession?.content.typst else { run.checks["untitledTabOpened"] = false; return }
        let draft = "= Draft\n\nNever saved.\n"
        untitled.buffer.replaceText(draft)

        let dirty = WindowRegistry.shared.allDirtyDocuments()
        run.checks["bothDocumentsAreDirty"] = dirty.count == 2
        run.checks["untitledNeedsSaveAs"] = dirty.contains { $0.needsSaveAs } && dirty.contains { !$0.needsSaveAs }

        let target = directory.appendingPathComponent("draft.typ")
        let typstPanel = Counter(), markdownPanel = Counter()
        let savePrompt = prompt(.save, saveTo: target, typstCalls: typstPanel, markdownCalls: markdownPanel)
        var allSaved = true
        for document in dirty {
            let saved = await document.saveForCloseInBackground(using: savePrompt, whileApproved: { true }, didAdoptImages: { true })
            allSaved = allSaved && saved
        }
        run.checks["allSavedByTheQuitPath"] = allSaved
        run.checks["fileTabWrittenInPlace"] = disk(url) == Data(edited.utf8)
        run.checks["untitledTabWrittenToTheChosenFile"] = disk(target) == Data(draft.utf8)
        run.checks["typstPanelAskedNotMarkdownPanel"] = typstPanel.count == 1 && markdownPanel.count == 0
        run.checks["nothingLeftDirty"] = WindowRegistry.shared.allDirtyDocuments().isEmpty
        owner.sessions.values.forEach { $0.content.typst?.cleanup() }
    }

    // MARK: state

    private static let stateSource = tenPageSource()

    private static func stateWrite(_ run: inout Run, owner: TabManager, directory: URL) async {
        let url = directory.appendingPathComponent("state.typ")
        do { try Data(stateSource.utf8).write(to: url) } catch { run.errors.append("Scratch file: \(error)"); return }
        owner.openDocument(url: url, isSecurityScoped: false)
        guard let session = owner.activeSession, let content = session.content.typst else {
            run.checks["opened"] = false
            return
        }
        let compiled = await waitUntil(60) { content.status == .upToDate && content.preview.hasView && content.preview.pageCount >= 10 }
        run.preconditions["previewViewMounted"] = content.preview.hasView
        run.preconditions["compiled"] = compiled
        guard run.preconditions.values.allSatisfy({ $0 }) else { return }
        content.buffer.cursorOffset = 60
        owner.setTypstLayout(.previewOnly, for: session.id)
        owner.flushActiveTabViewState()
        let saved = DocumentStateStore.shared.state(for: url)?.typstViewState
        run.checks["cursorSaved"] = saved?.cursorOffset == 60
        run.checks["layoutSaved"] = saved?.layout == "previewOnly"
        run.checks["previewPlaceSaved"] = saved?.previewPage != nil && saved?.previewPoint != nil
        // A reader who had scrolled to page 6: what the next launch must restore.
        var scrolled = saved ?? TypstViewState()
        scrolled.previewPage = 5
        scrolled.previewPoint = CGPoint(x: 0, y: 300)
        scrolled.previewIsAutoScaling = false
        scrolled.previewScale = 1
        DocumentStateStore.shared.save(.typst(scrolled), for: url)
        DocumentStateStore.shared.flush()
        run.checks["storeFlushed"] = DocumentStateStore.shared.state(for: url)?.typstViewState == scrolled
        // A second file with its own state, opened by the next launch in a new tab.
        let second = directory.appendingPathComponent("second.typ")
        do { try Data("= Second\n\nAnother file with state of its own.\n".utf8).write(to: second) } catch { run.errors.append("Scratch file: \(error)"); return }
        DocumentStateStore.shared.save(.typst(TypstViewState(cursorOffset: 12, layout: "sourceOnly")), for: second)
        DocumentStateStore.shared.flush()
        content.cleanup()
    }

    /// The second launch: the saved session reopens the file by itself (the previous launch left its tab
    /// in the session), and the view state saved for it must come back with it.
    private static func stateRead(_ run: inout Run, owner: TabManager, directory: URL) async {
        let url = directory.appendingPathComponent("state.typ")
        run.preconditions["stateFileFromThePreviousLaunch"] = disk(url) == Data(stateSource.utf8)
        run.preconditions["storeHasTheRecord"] = DocumentStateStore.shared.state(for: url)?.typstViewState?.previewPage == 5
        guard run.preconditions.values.allSatisfy({ $0 }) else { return }
        let canonical = url.glossaCanonicalDocumentURL
        func restored() -> (TabManager, TabSession, TypstContent)? {
            for group in WindowRegistry.shared.allOpenTabs() {
                for session in group.tabManager.sessions.values {
                    if let content = session.content.typst, content.buffer.url?.glossaCanonicalDocumentURL == canonical {
                        return (group.tabManager, session, content)
                    }
                }
            }
            return nil
        }
        _ = await waitUntil(30) { restored() != nil }
        guard let (manager, session, content) = restored() else {
            run.checks["sessionRestoredTheTypstTab"] = false
            return
        }
        run.checks["sessionRestoredTheTypstTab"] = true
        run.checks["cursorRestored"] = content.buffer.cursorOffset == 60
        run.checks["layoutRestored"] = manager.typstLayout(for: session.id) == .previewOnly
        // The preview must be on show to say where it is: the previous launch left it in "preview only".
        let compiled = await waitUntil(60) { content.status == .upToDate && content.preview.hasView && content.preview.pageCount >= 10 }
        run.preconditions["previewViewMounted"] = content.preview.hasView
        run.checks["compiledAfterRestore"] = compiled
        guard compiled else { return }
        await sleep(0.5)
        let place = content.preview.capturePosition()
        run.checks["previewPageRestored"] = place?.page == 5
        run.checks["previewPointRestored"] = abs((place?.point.y ?? -1) - 300) < 10

        // A file opened into a new tab gets its own state too (the other way a tab is made).
        let second = directory.appendingPathComponent("second.typ")
        let tabsBefore = manager.tabs.count
        manager.openDocument(url: second, isSecurityScoped: false)
        let secondSession = manager.activeSession
        run.checks["secondFileOpensInANewTab"] = manager.tabs.count == tabsBefore + 1 && secondSession !== session
        run.checks["secondCursorRestored"] = secondSession?.content.typst?.buffer.cursorOffset == 12
        run.checks["secondLayoutRestored"] = secondSession.map { manager.typstLayout(for: $0.id) } == .sourceOnly
        secondSession?.content.typst?.cleanup()
        content.cleanup()
    }

    // MARK: restore

    private static func restore(_ run: inout Run, delegate: AppDelegate) async {
        run.preconditions["restoreHookRan"] = true
        _ = await waitUntil(30) { WindowRegistry.shared.allOpenTabs().contains { !$0.tabs.isEmpty && $0.tabs.contains { $0.documentURL != nil } } }
        await sleep(1.5)
        let groups = WindowRegistry.shared.allOpenTabs()
        let sessions = groups.flatMap { $0.tabManager.sessions.values }
        let typst = sessions.compactMap { $0.content.typst }
        run.checks["oneTypstTabRestored"] = typst.count == 1
        run.checks["restoredAsTypstKind"] = sessions.contains { $0.contentKind == .typst }
        run.checks["exactRestoredSource"] = typst.first?.buffer.text.utf16.elementsEqual(restoredSource.utf16) == true
        run.checks["restoredTabIsClean"] = typst.first?.isDirty == false
        run.checks["tabTitleFromFile"] = groups.flatMap(\.tabs).contains { $0.title == "restored" }
        run.checks["noOpenPanel"] = !NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible }
        typst.forEach { $0.cleanup() }
    }

    // MARK: Waiting

    private static func waitUntil(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            await sleep(0.01)
        }
        return condition()
    }

    private static func registered(_ window: NSWindow, owner: TabManager) async -> Bool {
        await waitUntil(1) { window.isVisible && WindowRegistry.shared.window(for: owner) === window }
    }

    private static func sleep(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    // MARK: Report

    private static func finish(_ scenario: String, _ run: Run) -> Never {
        let env = AppEnvironment.current
        let qualified = run.errors.isEmpty && run.preconditions.values.allSatisfy { $0 }
        let passed = qualified && !run.checks.isEmpty && run.checks.values.allSatisfy { $0 }
        let code: Int32 = passed ? 0 : (qualified ? 1 : 2)
        let report = Report(runID: env.value("QA_RUN_ID") ?? "missing", bundleID: Bundle.main.bundleIdentifier ?? "missing",
                            scenario: scenario, status: passed ? "passed" : (qualified ? "failed" : "invalid"),
                            exitStatus: code, qualified: qualified, passed: passed, preconditions: run.preconditions,
                            checks: run.checks, metrics: run.metrics, errors: run.errors)
        guard let output = env.value("QA_OUTPUT_DIR"), output.hasPrefix("/") else { exit(2) }
        do {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: directory.appendingPathComponent("typst-\(scenario).json"), options: .atomic)
            print("TYPST QA \(report.status) [\(scenario)]: \(directory.path)")
            fflush(stdout)
            exit(code)
        } catch {
            FileHandle.standardError.write(Data("TYPST QA invalid: \(error)\n".utf8))
            exit(2)
        }
    }
}
#endif
