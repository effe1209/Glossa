//
//  TabManager+ProjectSession.swift
//  Glossa
//
//  A project tab across launches: its state goes into the folder's record in `TypstWorkspaceStore` whenever the window's
//  session is saved, and is put back when the folder is opened again, whether by the restored session or by File ▸ Open
//  Folder. The rules are in `TypstProjectSession`.
//

import Foundation

extension TabManager {
    /// The project that tab `tabID` shows, with its content.
    func typstProject(in tabID: UUID) -> (project: TypstProject, content: TypstContent)? {
        guard let content = sessions[tabID]?.content.typst, let files = content.projectFiles,
              let project = TypstProjectManager.shared.project(folder: files.root) else { return nil }
        return (project, content)
    }

    /// Writes what the project tab shows now into the folder's record.
    func rememberProject(in tabID: UUID) {
        guard let (project, content) = typstProject(in: tabID), let files = content.projectFiles,
              let state = sessions[tabID]?.uiState else { return }
        let session = files.sessionState
        let snapshot = TypstProjectSession.Snapshot(
            openFiles: session.openFiles, activeFile: session.active, cursors: session.cursors,
            layout: state.typstLayout.stateName, sourceFraction: Double(state.typstSourceFraction),
            explorerWidth: Double(state.typstExplorerWidth), explorerIsVisible: state.showingOutline)
        TypstProjectManager.shared.updateWorkspace(of: project) { TypstProjectSession.write(snapshot, into: &$0) }
    }

    /// Puts a project that has just been opened back as it was left: the files that were open, the one in front, the
    /// cursors and the layout. Files that are gone are skipped.
    func restoreProject(in tabID: UUID) {
        guard let (project, content) = typstProject(in: tabID), let files = content.projectFiles,
              let record = TypstProjectManager.shared.workspace(of: project) else { return }
        let plan = TypstProjectSession.plan(from: record, main: files.main, isOpenable: { files.isOpenable($0) })
        for path in plan.files {
            guard content.showFile(path) else { continue }
            if let offset = plan.cursors[path], let buffer = files.buffer(for: path) {
                buffer.cursorOffset = min(offset, buffer.text.utf16.count)
            }
        }
        // The main file stays in front unless another was.
        if let active = plan.active { content.showFile(active) } else { content.showFile(files.main) }
        if let name = plan.layout, let layout = TypstTabLayout(stateName: name) { sessions[tabID]?.uiState.typstLayout = layout }
        if let fraction = plan.sourceFraction { setTypstSourceFraction(CGFloat(fraction), for: tabID) }
        if let width = plan.explorerWidth { setTypstExplorerWidth(CGFloat(width), for: tabID) }
        if let visible = plan.explorerIsVisible { sessions[tabID]?.uiState.showingOutline = visible }
    }
}
