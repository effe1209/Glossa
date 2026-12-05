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

    // MARK: Renaming

    private func rename(_ path: String, _ operations: TypstFileOperations, _ content: TypstContent, _ explorer: TypstExplorerModel?) {
        guard canChange(path, "renamed", content) else { return }
        let current = (path as NSString).lastPathComponent
        guard let name = Self.askForName(title: "Rename “\(current)”", message: "New name:", initial: current, button: "Rename"),
              name != current else { return }
        let wasActive = content.projectFiles?.active
        let affected = openFiles(under: path, in: content)
        // What is open under it closes first (nothing with unsaved changes gets here), and comes back under its new name.
        affected.forEach { content.discardFile($0) }
        switch operations.rename(path, to: name) {
        case .success(let newPath):
            func moved(_ old: String) -> String { newPath + String(old.dropFirst(path.count)) }
            for old in affected { content.showFile(moved(old)) }
            if let wasActive { content.showFile(affected.contains(wasActive) ? moved(wasActive) : wasActive) }
            explorer?.reveal(newPath)
            explorer?.reload()
            scheduleSessionSave()
        case .failure(let failure):
            affected.forEach { content.showFile($0) }
            tell(failure, about: current)
        }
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
