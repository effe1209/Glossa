//
//  TypstTabView.swift
//  Glossa
//
//  A Typst tab: the source on the left, the preview on the right, a draggable divider between
//  them. The share the source takes is the tab's own (`TabUIState.typstSourceFraction`).
//

import AppKit
import SwiftUI
import TypstCore

struct TypstTabView: View {
    let tabID: UUID
    let content: TypstContent
    let isActive: Bool
    @Binding var showingSearch: Bool
    let searchFocusRequest: Int
    let tabManager: TabManager
    @Environment(\.openSettings) private var openSettings

    init(tabID: UUID, content: TypstContent, isActive: Bool = true, showingSearch: Binding<Bool> = .constant(false),
         searchFocusRequest: Int = 0, tabManager: TabManager) {
        self.tabID = tabID
        self.content = content
        self.isActive = isActive
        self._showingSearch = showingSearch
        self.searchFocusRequest = searchFocusRequest
        self.tabManager = tabManager
        // A file reopened where its cursor was starts with that place selected.
        let offset = content.activeBuffer.cursorOffset
        _selection = State(initialValue: offset > 0 ? TypstSelectionRequest(range: offset..<offset, token: 1)
                                                    : TypstSelectionRequest(range: nil, token: 0))
    }

    /// Source font size until Typst has its own setting.
    private static let sourceFontSize: CGFloat = 14

    @State private var settingsManager = SettingsManager.shared
    @State private var selection: TypstSelectionRequest
    /// Bumps as Find closes, so the source takes the keyboard back.
    @State private var sourceFocusToken = 0
    /// Where Go to Line asked the source to land.
    @State private var reveal = SourceLineReveal(line: 0, token: 0)
    /// The file column of a project tab; nil for a single file.
    @State private var explorer: TypstExplorerModel?

    private var fraction: CGFloat { tabManager.typstSourceFraction(for: tabID) }

    /// Clearance for the floating tab bar and toolbar the tab sits beneath.
    private var topInset: CGFloat { TopChromeView.height(toolbarScale: settingsManager.toolbarScale) }

    var body: some View {
        VStack(spacing: 0) {
            panes
            TypstDiagnosticsBar(store: content.diagnostics, onSelect: { item in
                // A problem in another file of the project opens that file first.
                if let file = item.file, content.projectFiles != nil, file != content.projectFiles?.active { openFile(file) }
                guard let range = item.utf16Range else { return }
                selection = TypstSelectionRequest(range: range, token: selection.token + 1)
            }, onLocate: { item in
                if let file = item.file, content.projectFiles != nil, file != content.projectFiles?.active { openFile(file) }
                if let message = content.locateMissingFile(for: item) { tabManager.postTransientToast(message, duration: 4) }
            }, onRetry: { content.compileNow() }, onFontSettings: { SettingsPaneRequest.request(.typst); openSettings() })
        }
        .task { content.beginCompiling() }
        .task { openExplorerIfProject() }
        // A single file that became a project gets its file column too.
        .onChange(of: content.projectFiles != nil) { _, _ in openExplorerIfProject() }
        // Until the folder is watched, a compilation is when the tree is read again.
        .onChange(of: content.diagnostics.generation) { _, _ in explorer?.reload() }
        // Something in the folder changed on disk: the tree is read again, and a file that was reloaded is said.
        .onChange(of: content.folderChanges) { _, _ in explorer?.reload() }
        .onChange(of: content.reloadNotice) { _, notice in
            guard !notice.names.isEmpty else { return }
            let names = notice.names.map { "“\($0)”" }.joined(separator: ", ")
            tabManager.postTransientToast("\(names) changed on disk and \(notice.names.count == 1 ? "was" : "were") updated.", duration: 3)
        }
        .onChange(of: content.folderIsGone) { _, gone in
            if gone { tabManager.postTransientToast("The project folder is no longer there. Your open files are kept.", duration: 4) }
        }
        // Export on save: the first PDF written, and a PDF that could not be updated.
        .onChange(of: content.autoExportNotice) { _, notice in
            if let message = notice.message { tabManager.postTransientToast(message, duration: 3) }
        }
        // Export PDF: say what was written.
        .onChange(of: content.pdfExports) { _, notice in
            guard let name = notice.name else { return }
            tabManager.postTransientToast("Exported “\(name)” as \(notice.standard.title).")
        }
        // Show in Preview: a hidden preview comes up; a place the preview does not have is said.
        .onChange(of: content.previewRequests) { _, _ in
            if !layout.showsPreview { tabManager.setTypstLayout(.split, for: tabID) }
        }
        .onChange(of: content.previewMisses) { _, _ in
            tabManager.postTransientToast("This text has no place in the preview yet.")
        }
        // A double click or ⌘-click on the preview: select where the text came from, and type there.
        .onChange(of: content.sourceJump) { _, jump in
            guard let range = jump.range else { return }
            if !layout.showsSource { tabManager.setTypstLayout(.split, for: tabID) }
            selection = TypstSelectionRequest(range: range, token: selection.token + 1)
            sourceFocusToken += 1
        }
        .sheet(isPresented: showingGoToLineBinding) { goToLineDialog }
        .onChange(of: showingSearch) { wasShowing, isShowing in
            if wasShowing, !isShowing, isActive { sourceFocusToken += 1 }
        }
    }

    // MARK: Go to Line

    /// Gated on `isActive`, as the other tabs' are: a hidden warm tab's window-modal sheet would strand
    /// over the visible tab and move the wrong document.
    private var showingGoToLineBinding: Binding<Bool> {
        Binding(
            get: { isActive && tabManager.showingGoToPage(for: tabID) },
            set: { tabManager.setShowingGoToPage($0, for: tabID) }
        )
    }

    private var goToLineDialog: some View {
        GoToDialog(
            title: "Go to Line",
            prompt: "Line number",
            onSubmit: { line in
                if let problem = TypstGoToLine.problem(with: line, in: content.activeBuffer.text) { return problem }
                // A jump into a source that is not on screen brings it back.
                if !layout.showsSource { tabManager.setTypstLayout(.split, for: tabID) }
                reveal = SourceLineReveal(line: line - 1, token: reveal.token + 1)
                sourceFocusToken += 1
                return nil
            },
            isPresented: showingGoToLineBinding
        )
    }

    // MARK: Project files

    private var fileBarHeight: CGFloat { content.projectFiles != nil && layout.showsSource ? TypstFileBar.height : 0 }

    /// Opens a file of the project into the source; says so when it cannot be.
    private func openFile(_ path: String) {
        guard content.showFile(path) else {
            switch content.openFailure {
            case .notText: tabManager.postTransientToast("“\(path)” is not a text file.")
            case .notInProject, .none: tabManager.postTransientToast("“\(path)” is not a file of this project.")
            case .unreadable: tabManager.postTransientToast("“\(path)” could not be read.")
            }
            return
        }
        if !layout.showsSource { tabManager.setTypstLayout(.split, for: tabID) }
        sourceFocusToken += 1
        tabManager.scheduleSessionSave()
    }

    /// The split button: two columns (the file after this one on the right), or back to one.
    private func toggleSplit() {
        guard let files = content.projectFiles else { return }
        if files.secondary != nil { closeSplit() } else { openToSide(files.neighbor(by: 1)) }
    }

    private func openToSide(_ path: String) {
        guard content.projectFiles?.openToSide(path) == true else {
            tabManager.postTransientToast("Open another file first to split the editor.")
            return
        }
        if !layout.showsSource { tabManager.setTypstLayout(.split, for: tabID) }
    }

    private func closeSplit() { content.projectFiles?.closeSplit() }

    private func moveFile(_ path: String, to index: Int) {
        guard content.projectFiles?.move(path, to: index) == true else { return }
        tabManager.scheduleSessionSave()
    }

    private func closeFile(_ path: String) {
        tabManager.closeProjectFile(path, in: content)
        tabManager.scheduleSessionSave()
    }

    private var project: TypstProject? { TypstProjectManager.shared.project(owner: tabManager, tabID: tabID) }

    private func openExplorerIfProject() {
        guard explorer == nil, let project else { return }
        explorer = TypstExplorerModel(root: project.folder)
    }

    /// The file column is there for a project, when ⌥⌘S has not hidden it.
    private var explorerWidth: CGFloat {
        explorer != nil && tabManager.showingOutline(for: tabID) ? tabManager.typstExplorerWidth(for: tabID) : 0
    }

    /// The narrowest a column of code is left by the split editor.
    static let minColumnWidth: CGFloat = 340

    private var layout: TypstTabLayout { tabManager.typstLayout(for: tabID) }

    private var panes: some View {
        GeometryReader { proxy in
            let explorerWidth = explorerWidth
            let total = max(1, proxy.size.width - explorerWidth)
            // Two columns of code need room: where the split would leave each under `minColumnWidth`, the preview steps aside
            // until the reader goes back to one column.
            let layout: TypstTabLayout = content.projectFiles?.secondary != nil && self.layout == .split
                && (total * fraction) / 2 < Self.minColumnWidth ? .sourceOnly : self.layout
            let sourceWidth: CGFloat = switch layout {
            case .sourceOnly: total
            case .split: (total * fraction).rounded()
            case .previewOnly: 0
            }
            // Two columns when the reader split the editor: each takes half of the source's width.
            let secondaryBuffer: TypstBuffer? = layout.showsSource ? content.projectFiles?.secondary.flatMap { content.projectFiles?.buffer(for: $0) } : nil
            let firstBuffer: TypstBuffer = content.projectFiles.flatMap { $0.buffer(for: $0.primary) } ?? content.activeBuffer
            let secondActive = secondaryBuffer != nil && content.projectFiles?.focusesSecondary == true
            let columnWidth = secondaryBuffer == nil ? sourceWidth : ((sourceWidth - 1) / 2).rounded(.down)
            ZStack(alignment: .leading) {
                Color(nsColor: .textBackgroundColor).ignoresSafeArea()
                HStack(spacing: 0) {
                    if let explorer, explorerWidth > 0 {
                        TypstExplorerView(model: explorer, projectName: project?.folder.lastPathComponent ?? "",
                                          mainFile: { if case .resolved(let path, _)? = project?.mainFile { return path } else { return nil } }(),
                                          activeFile: content.projectFiles?.active,
                                          badges: TypstExplorerView.badges(from: content.diagnostics), topInset: topInset,
                                          onOpen: { openFile($0) },
                                          onAction: { tabManager.performExplorerAction($0, in: content, tab: tabID, explorer: explorer) })
                            .frame(width: explorerWidth)
                        Divider()
                    }
                    if layout.showsSource {
                        // Tied to the content, so a different document gets a fresh editor.
                        TypstSourceEditor(
                            buffer: firstBuffer,
                            text: firstBuffer.text,
                            fontSize: Self.sourceFontSize,
                            topInset: topInset + fileBarHeight,
                            appearanceName: nil,
                            reveal: reveal,
                            selection: selection,
                            underlines: content.underlineSet(forFile: content.projectFiles?.primary),
                            find: content.find,
                            focusToken: sourceFocusToken,
                            completions: content.completionProvider,
                            snippetPort: content.snippets,
                            pasteImage: { [weak content] in content?.pasteImage(from: $0) ?? false },
                            isActive: !secondActive,
                            onFocus: { [weak content] in content?.focusColumn(second: false) }
                        )
                        .id(ObjectIdentifier(firstBuffer))
                        .frame(width: columnWidth)
                    }
                    if let secondaryBuffer {
                        Divider()
                        TypstSourceEditor(
                            buffer: secondaryBuffer,
                            text: secondaryBuffer.text,
                            fontSize: Self.sourceFontSize,
                            topInset: topInset + fileBarHeight,
                            appearanceName: nil,
                            reveal: reveal,
                            selection: selection,
                            underlines: content.underlineSet(forFile: content.projectFiles?.secondary),
                            find: content.find,
                            focusToken: sourceFocusToken,
                            completions: content.completionProvider,
                            snippetPort: content.snippets,
                            pasteImage: { [weak content] in content?.pasteImage(from: $0) ?? false },
                            isActive: secondActive,
                            onFocus: { [weak content] in content?.focusColumn(second: true) }
                        )
                        .id(ObjectIdentifier(secondaryBuffer))
                        .frame(width: columnWidth)
                    }
                    if layout == .split { Divider() }
                    if layout.showsPreview {
                        TypstPreviewView(coordinator: content.preview)
                            .padding(.top, topInset)
                            .frame(maxWidth: .infinity)
                            .overlay(alignment: .bottomTrailing) { TypstZoomControl(preview: content.preview).padding(14) }
                    }
                }
                if layout.showsSource {
                    // The code scrolls under the top chrome: from the file bar up to the window's edge it is hidden by glass
                    // so thick that nothing of it can be read.
                    Rectangle()
                        .fill(.ultraThickMaterial)
                        .overlay(Color(nsColor: .textBackgroundColor).opacity(0.85))
                        .frame(width: sourceWidth, height: topInset)
                        .offset(x: explorerWidth)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                }
                if let files = content.projectFiles, layout.showsSource {
                    TypstFileBar(files: files, onSelect: { content.focusColumn(second: false); openFile($0) }, onClose: { closeFile($0) }, onMove: { moveFile($0, to: $1) },
                                 onToggleSplit: { toggleSplit() }, onOpenToSide: { openToSide($0) })
                        .frame(width: columnWidth)
                        .offset(x: explorerWidth)
                        .padding(.top, topInset)
                        .frame(maxHeight: .infinity, alignment: .top)
                    if secondaryBuffer != nil {
                        TypstSecondaryFileBar(files: files, onSelect: { openToSide($0) }, onClose: { closeSplit() })
                            .frame(width: columnWidth)
                            .offset(x: explorerWidth + columnWidth + 1)
                            .padding(.top, topInset)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                if layout == .split {
                    SplitDividerHandle(
                        totalWidth: total,
                        fraction: fraction,
                        onChange: { tabManager.setTypstSourceFraction($0, for: tabID) },
                        onReset: { tabManager.setTypstSourceFraction(0.5, for: tabID) }
                    )
                    .frame(width: SplitDividerHandle.hitWidth)
                    .offset(x: explorerWidth + sourceWidth - SplitDividerHandle.hitWidth / 2)
                    .padding(.top, topInset)
                }
                if explorerWidth > 0 {
                    SplitDividerHandle(
                        totalWidth: proxy.size.width,
                        fraction: explorerWidth / max(1, proxy.size.width),
                        onChange: { tabManager.setTypstExplorerWidth($0 * proxy.size.width, for: tabID) },
                        onReset: { tabManager.setTypstExplorerWidth(TypstExplorerView.defaultWidth, for: tabID) }
                    )
                    .frame(width: SplitDividerHandle.hitWidth)
                    .offset(x: explorerWidth - SplitDividerHandle.hitWidth / 2)
                    .padding(.top, topInset)
                }
            }
        }
        .overlay(alignment: .bottom) {
            FindOverlay(driver: content.find, isActive: isActive, showingSearch: $showingSearch,
                        focusRequest: searchFocusRequest)
        }
    }
}