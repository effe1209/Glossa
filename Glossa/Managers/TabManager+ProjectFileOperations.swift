//
//  TabManager+ProjectFileOperations.swift
//  Glossa
//
//  What the explorer's menu does to the files of a project tab: asks for a name when one is needed, runs the operation
//  (`TypstFileOperations`), and keeps the tab in step: a new file opens, the files that were open under something renamed
//  or trashed close (a file with unsaved changes is never lost: the reader is asked to save or close it first), and the
//  explorer reads the folder again. The main file stays where it is: it cannot be renamed, moved to the Trash or
//  have its folder renamed from here.
//

import AppKit
import Foundation

extension TabManager {
    func performExplorerAction(_ action: TypstExplorerAction, in content: TypstContent, tab: UUID, explorer: TypstExplorerModel?) {
        guard let files = content.projectFiles else { return }
        let operations = TypstFileOperations(root: files.root)
        switch action {
        case .newFile(let folder): create(.file, in: folder, operations, content, explorer)
        case .newFolder(let folder): create(.folder, in: folder, operations, content, explorer)
        case .rename(let path): rename(path, operations, content, explorer)
        case .duplicate(let path):
            report(operations.duplicate(path), then: { explorer?.reveal($0); explorer?.reload() })
        case .copy(let path):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([operations.url(for: path) as NSURL])
        case .paste(let folder): paste(into: folder, operations, explorer)
        case .reveal(let path): NSWorkspace.shared.activateFileViewerSelecting([operations.url(for: path)])
        case .trash(let path): trash(path, operations, content, explorer)
        case .move(let path, let folder): move(path, into: folder, operations, content, explorer)
        }
    }

    // MARK: Making

    private func create(_ kind: TypstFileOperations.Kind, in folder: String, _ operations: TypstFileOperations,
                        _ content: TypstContent, _ explorer: TypstExplorerModel?) {
        let title = kind == .file ? "New Typst File" : "New Folder"
        let place = folder.isEmpty ? "the project folder" : "“\(folder)”"
        guard let name = Self.askForName(title: title, message: "Name of the new \(kind == .file ? "file" : "folder") in \(place).",
                                         initial: "", button: "Create") else { return }
        report(operations.create(kind, named: name, in: folder), then: { path in
            explorer?.reveal(path)
            explorer?.reload()
            if kind == .file { content.showFile(path) }
            scheduleSessionSave()
        })
    }

    // MARK: Renaming and moving

    private func rename(_ path: String, _ operations: TypstFileOperations, _ content: TypstContent, _ explorer: TypstExplorerModel?) {
        guard canChange(path, "renamed", content) else { return }
        let current = (path as NSString).lastPathComponent
        guard let name = Self.askForName(title: "Rename “\(current)”", message: "New name:", initial: current, button: "Rename"),
              name != current else { return }
        let parent = (path as NSString).deletingLastPathComponent
        let planned = parent.isEmpty ? name : parent + "/" + name
        Task { @MainActor in
            await relocate(path, to: planned, button: "Rename Only", operations, content, explorer, about: current) { operations.rename(path, to: name) }
        }
    }

    private func move(_ path: String, into folder: String, _ operations: TypstFileOperations, _ content: TypstContent, _ explorer: TypstExplorerModel?) {
        guard canChange(path, "moved", content) else { return }
        let name = (path as NSString).lastPathComponent
        let planned = folder.isEmpty ? name : folder + "/" + name
        guard planned != path else { return }
        Task { @MainActor in
            await relocate(path, to: planned, button: "Move Only", operations, content, explorer, about: name) { operations.move(path, into: folder) }
        }
    }

    /// Renames or moves `path` (`perform` does it on disk and says where it went), keeping the tab and the paths other files
    /// write in step: the reader sees which paths would change and decides first. What is open under `path` closes before the
    /// move (nothing with unsaved changes gets here) and comes back under its new path.
    private func relocate(_ path: String, to planned: String, button: String, _ operations: TypstFileOperations, _ content: TypstContent,
                          _ explorer: TypstExplorerModel?, about name: String, perform: () -> Result<String, TypstFileOperations.Failure>) async {
        guard let files = content.projectFiles else { return }
        let wasActive = files.active
        let affected = openFiles(under: path, in: content)
        let update = Self.referenceUpdate(for: path, to: planned, files: files)
        var applyUpdate = !update.isEmpty
        if applyUpdate {
            switch await Self.askAboutReferences(update, otherChoice: button) {
            case .update: break
            case .leave: applyUpdate = false
            case .cancel: return
            }
        }
        affected.forEach { content.discardFile($0) }
        switch perform() {
        case .success(let newPath):
            func moved(_ old: String) -> String { newPath + String(old.dropFirst(path.count)) }
            if applyUpdate, newPath == planned { applyReferenceUpdate(update, to: content, root: files.root, closing: affected) }
            for old in affected { content.showFile(moved(old)) }
            content.showFile(affected.contains(wasActive) ? moved(wasActive) : wasActive)
            explorer?.reveal(newPath)
            explorer?.reload()
            scheduleSessionSave()
        case .failure(let failure):
            affected.forEach { content.showFile($0) }
            tell(failure, about: name)
        }
    }

    // MARK: Paths in the other files

    private enum ReferenceChoice { case update, leave, cancel }

    /// What the paths of the project's Typst files would become if `path` went to `planned`; an open file counts with the text
    /// it has now.
    private static func referenceUpdate(for path: String, to planned: String, files: TypstProjectFiles) -> TypstReferenceUpdate {
        let list = Set(TypstReferenceUpdate.typstFiles(under: files.root)).union(files.order.filter { $0.hasSuffix(".typ") })
        let maximumBytes = 2_000_000
        return TypstReferenceUpdate.plan(files: Array(list), from: path, to: planned, textOf: { file in
            if let buffer = files.buffer(for: file) { return buffer.text }
            let url = files.url(for: file)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int, size <= maximumBytes else { return nil }
            return try? String(contentsOf: url, encoding: .utf8)
        }, exists: { FileManager.default.fileExists(atPath: files.url(for: $0).path) })
    }

    private static func askAboutReferences(_ update: TypstReferenceUpdate, otherChoice: String) async -> ReferenceChoice {
        guard !TestEnvironment.isRunningTests else { return .update }
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = "Update the paths that point to it?"
        alert.informativeText = update.summary() + "\n\nOpen files change in the editor (undo with ⌘Z) and are saved when you save; the others are saved now."
        alert.addButton(withTitle: "Update Paths")
        alert.addButton(withTitle: otherChoice)
        alert.addButton(withTitle: "Cancel")
        func choice(_ response: NSApplication.ModalResponse) -> ReferenceChoice {
            switch response {
            case .alertFirstButtonReturn: return .update
            case .alertSecondButtonReturn: return .leave
            default: return .cancel
            }
        }
        // A sheet on the window: it shows even when the move was just dropped, which a modal panel does not always.
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return choice(alert.runModal()) }
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: choice($0)) }
        }
    }

    /// Writes the files that are not open, and changes the buffers of those that are (one undo step each).
    private func applyReferenceUpdate(_ update: TypstReferenceUpdate, to content: TypstContent, root: URL, closing moved: [String]) {
        guard let files = content.projectFiles else { return }
        let open = Set(files.order).subtracting(moved)
        let failed = update.writeClosedFiles(under: root, isOpen: { open.contains($0) })
        for change in update.files where open.contains(change.oldPath) {
            if let buffer = files.buffer(for: change.oldPath) { Self.replace(buffer, with: change.outcome.text, actionName: "Update Paths") }
        }
        if let first = failed.first { postTransientToast("Could not update the paths in “\(first)”.") }
    }

    /// Gives a buffer new text so that Undo brings the old text back (and Redo this one again).
    private static func replace(_ buffer: TypstBuffer, with text: String, actionName: String) {
        let old = buffer.text
        buffer.replaceText(text)
        buffer.undo.manager.registerUndo(withTarget: buffer) { target in replace(target, with: old, actionName: actionName) }
        buffer.undo.manager.setActionName(actionName)
    }

    // MARK: Pasting

    private func paste(into folder: String, _ operations: TypstFileOperations, _ explorer: TypstExplorerModel?) {
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { postTransientToast("There are no files to paste: copy a file first."); return }
        let result = operations.copy(urls, into: folder)
        if let first = result.made.first { explorer?.reveal(first) }
        explorer?.reload()
        if let (url, failure) = result.failures.first { tell(failure, about: url.lastPathComponent) }
    }

    // MARK: Trash

    private func trash(_ path: String, _ operations: TypstFileOperations, _ content: TypstContent, _ explorer: TypstExplorerModel?) {
        guard canChange(path, "moved to the Trash", content) else { return }
        let affected = openFiles(under: path, in: content)
        switch operations.trash(path) {
        case .success:
            affected.forEach { content.discardFile($0) }
            explorer?.reload()
            scheduleSessionSave()
        case .failure(let failure):
            tell(failure, about: (path as NSString).lastPathComponent)
        }
    }

    // MARK: Shared

    /// The open files that are `path` or lie inside it.
    private func openFiles(under path: String, in content: TypstContent) -> [String] {
        (content.projectFiles?.order ?? []).filter { $0 == path || $0.hasPrefix(path + "/") }
    }

    /// Whether `path` can be renamed or trashed now: the main file cannot, and nothing under it may have unsaved changes.
    private func canChange(_ path: String, _ verb: String, _ content: TypstContent) -> Bool {
        guard let files = content.projectFiles else { return false }
        let affected = openFiles(under: path, in: content)
        if affected.contains(files.main) {
            postTransientToast("The main file can’t be \(verb) from here: “\(files.main)” is what Glossa compiles.")
            return false
        }
        if let dirty = affected.first(where: { files.buffer(for: $0)?.isDirty == true }) {
            postTransientToast("Save or close “\(dirty)” first: it has changes that would be lost.")
            return false
        }
        return true
    }

    private func report(_ result: Result<String, TypstFileOperations.Failure>, then success: (String) -> Void) {
        switch result {
        case .success(let path): success(path)
        case .failure(let failure): tell(failure, about: "")
        }
    }

    private func tell(_ failure: TypstFileOperations.Failure, about name: String) {
        let subject = name.isEmpty ? "" : "“\(name)”: "
        switch failure {
        case .invalidName: postTransientToast("\(subject)that name can’t be used (no slashes, colons or dot at the start).")
        case .exists: postTransientToast("\(subject)a file or folder with that name is already there.")
        case .outsideProject: postTransientToast("\(subject)that place is not part of the project.")
        case .missing: postTransientToast("\(subject)it is no longer there.")
        case .failed(let message): postTransientToast("\(subject)\(message)")
        }
    }

    /// A name typed in a small panel; nil when the reader cancels. A seam for tests is not needed: the rules are in
    /// `TypstFileOperations`.
    private static func askForName(title: String, message: String, initial: String, button: String) -> String? {
        guard !TestEnvironment.isRunningTests else { return nil }
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
