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
            // The project lives as long as the tab that shows it.
            sessions[tab]?.content.typst?.onCleanup = { [weak manager, weak project] in
                guard let manager, let project else { return }
                manager.close(project)
            }
            // A project shows its files from the start; ⌥⌘S hides them.
            sessions[tab]?.uiState.showingOutline = true
            if bringsToFront { WindowRegistry.shared.bringToFront(for: self) }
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
