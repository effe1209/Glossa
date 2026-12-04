//
//  TabManager+Folders.swift
//  Glossa
//
//  File ▸ Open Folder…, and the folders that arrive from a drop, Finder or the Dock: the real panel and alerts behind
//  `TypstFolderOpening`. The folder is opened as a Typst project; its main file opens in a tab, and the project stays
//  open until that tab is closed.
//

import AppKit
import Foundation

extension TabManager {
    /// Asks for a folder and opens it as a Typst project.
    func openFolderPicker() {
        // A panel in the test host would hold every test behind it.
        guard !TestEnvironment.isRunningTests else { return }
        let panel = NSOpenPanel()
        panel.title = "Open Folder"
        panel.message = "Choose a folder to open as a Typst project."
        panel.prompt = "Open"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFolder(url, isSecurityScoped: true, bringsToFront: true)
    }

    /// Opens `url` as a Typst project (or brings forward the tab that has it already).
    func openFolder(_ url: URL, isSecurityScoped: Bool, bringsToFront: Bool) {
        closeFilePicker()
        let manager = TypstProjectManager.shared
        let seams = TypstFolderOpening.Seams(
            openFile: { [weak self] file in
                guard let self else { return nil }
                self.openDocument(url: file, isSecurityScoped: false, bringsToFront: bringsToFront)
                return self.tabID(for: file.glossaCanonicalDocumentURL) ?? self.tabID(for: file)
            },
            activate: { WindowRegistry.shared.activateProjectTab($0, bringsToFront: bringsToFront) },
            chooseMainFile: { Self.chooseMainFile(folderName: $0, candidates: $1) },
            tell: { [weak self] in self?.postTransientToast($0) })
        let outcome = TypstFolderOpening.run(folder: url, manager: manager, owner: self, seams: seams)
        if case .opened(let tab) = outcome, let project = manager.project(owner: self, tabID: tab) {
            // The folder is the compiler's root, and the tab can open the folder's other files.
            if case .resolved(let main, _) = project.mainFile { sessions[tab]?.content.typst?.attachProject(root: project.folder, main: main) }
            if let typst = sessions[tab]?.content.typst { wireDiskChanges(of: typst, tab: tab) }
            // The project lives as long as the tab that shows it.
            sessions[tab]?.content.typst?.onCleanup = { [weak manager, weak project] in
                guard let manager, let project else { return }
                manager.close(project)
            }
            // A project shows its files from the start; ⌥⌘S hides them.
            sessions[tab]?.uiState.showingOutline = true
            restoreProject(in: tab)
            if bringsToFront { WindowRegistry.shared.bringToFront(for: self) }
        }
    }

    /// What happens when a file of the project changes on disk under unsaved edits, or is deleted: the reader chooses, as
    /// for a Markdown note changed outside. Only the tab in front, in a visible window, asks; another waits for its turn
    /// (`TypstContent.checkOpenFiles` runs again when the tab comes to the front).
    private func wireDiskChanges(of content: TypstContent, tab: UUID) {
        content.diskConflictHandler = { [weak self, weak content] path, buffer, conflict in
            guard let self, let content, !self.isPresentingExternalChangePrompt, !TestEnvironment.isRunningTests,
                  self.activeTabID == tab, WindowRegistry.shared.window(for: self)?.isVisible == true,
                  NSApp.modalWindow == nil else { return }
            self.isPresentingExternalChangePrompt = true
            defer { self.isPresentingExternalChangePrompt = false }
            switch conflict {
            case .modified(let loaded):
                switch self.externalChangePrompt(path, true) {
                case .reload: buffer.reload(from: loaded)
                case .keepMine: buffer.acknowledgeDisk(date: loaded.modificationDate)
                case .cancel: break
                }
            case .missing:
                switch self.missingFilePrompt(path, buffer.isDirty) {
                case .keepOpen: buffer.keepAfterMissingFile()
                case .close:
                    if path == content.projectFiles?.main { self.closeTab(tab) } else { content.discardFile(path) }
                }
            }
        }
    }

    /// Closes a file of the project that is open beside the main one. With unsaved changes the reader chooses first.
    func closeProjectFile(_ path: String, in content: TypstContent) {
        guard let buffer = content.projectFiles?.buffer(for: path) else { return }
        if content.closeFile(path) { return }
        guard buffer.isDirty, !TestEnvironment.isRunningTests else { return }
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = "Do you want to save the changes made to “\(path)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if content.saveSync() { content.closeFile(path) } else { postTransientToast("“\(path)” could not be saved.") }
        case .alertSecondButtonReturn:
            content.discardFile(path)
        default:
            break
        }
    }

    /// Asks which of several documents is the project's main file.
    private static func chooseMainFile(folderName: String, candidates: [String]) -> String? {
        guard !TestEnvironment.isRunningTests else { return nil }
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = "Which file is the main document of “\(folderName)”?"
        alert.informativeText = "Typst compiles one file, which includes the others. Glossa remembers your choice for this folder."
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
        popup.addItems(withTitles: candidates)
        alert.accessoryView = popup
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return candidates[max(0, popup.indexOfSelectedItem)]
    }
}
