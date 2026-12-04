//
//  TypstProjectManager.swift
//  Glossa
//
//  Opening a folder as a Typst project, and keeping track of the ones open in the app. A folder is open in one place
//  only: opening it again (or a file inside it) finds the project that has it, whichever window holds it. Opening
//  takes the folder's permission and holds it until the project is closed, finds the main file (the reader's remembered
//  choice first, then the rules of `TypstMainFileResolver`), and remembers the folder in `TypstWorkspaceStore`. The
//  window that shows a project says so (`attach`), so other windows can bring it to the front.
//

import Foundation

/// One project folder that is open.
@MainActor
final class TypstProject {
    let id = UUID()
    /// The folder, with links resolved.
    let folder: URL
    /// The permission for the folder, held while the project is open.
    let access: TypstWorkspaceAccess
    /// Which file is compiled: resolved, or the reader has to choose.
    fileprivate(set) var mainFile: TypstMainFileResolver.Outcome
    /// What shows the project (a window's tab manager), and its tab there. Nothing holds the owner.
    fileprivate(set) weak var owner: AnyObject?
    fileprivate(set) var tabID: UUID?

    fileprivate init(folder: URL, access: TypstWorkspaceAccess, mainFile: TypstMainFileResolver.Outcome) {
        self.folder = folder
        self.access = access
        self.mainFile = mainFile
    }

    /// The main file's place, when it is known.
    var mainFileURL: URL? {
        guard case .resolved(let path, _) = mainFile else { return nil }
        return path.split(separator: "/").reduce(folder) { $0.appendingPathComponent(String($1)) }
    }

    /// The path of `url` from the project's root, when it lies inside the folder.
    func relativePath(of url: URL) -> String? {
        let target = TypstProjectManager.components(url)
        let base = TypstProjectManager.components(folder)
        guard target.count > base.count, Array(target.prefix(base.count)) == base else { return nil }
        return target[base.count...].joined(separator: "/")
    }
}

extension TypstProject: Equatable {
    nonisolated static func == (a: TypstProject, b: TypstProject) -> Bool { a === b }
}

@MainActor
final class TypstProjectManager {
    enum Failure: Equatable {
        case notAFolder
        case notReadable
    }

    enum Opened {
        case opened(TypstProject)
        /// The folder is already a project, in this window or another.
        case alreadyOpen(TypstProject)
        case failed(Failure)
    }

    private let store: TypstWorkspaceStore
    private let scope: TypstWorkspaceAccess.Scope
    private let fileManager: FileManager
    private(set) var projects: [TypstProject] = []

    init(store: TypstWorkspaceStore, scope: TypstWorkspaceAccess.Scope = .system, fileManager: FileManager = .default) {
        self.store = store
        self.scope = scope
        self.fileManager = fileManager
    }

    // MARK: Opening

    /// Opens `folder` (a URL the app can already reach: chosen in a panel, dropped, or sent by Finder).
    func open(folder url: URL) -> Opened {
        let folder = Self.canonical(url)
        if let existing = projects.first(where: { $0.folder == folder }) { return .alreadyOpen(existing) }
        return begin(folder: folder, access: TypstWorkspaceAccess(folder: url, scope: scope))
    }

    /// Opens the project whose folder a remembered bookmark finds, as when the app starts again.
    func open(bookmark: Data) -> Result<Opened, TypstWorkspaceAccess.Failure> {
        // A bookmark resolves to a folder that may already be open: nothing is opened twice.
        switch TypstWorkspaceAccess.open(bookmark: bookmark, scope: scope) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let opened):
            let folder = Self.canonical(opened.access.folder)
            if let existing = projects.first(where: { $0.folder == folder }) {
                opened.access.release()
                return .success(.alreadyOpen(existing))
            }
            return .success(begin(folder: folder, access: opened.access))
        }
    }

    /// The bookmark kept for the folder is always a fresh one: a stale bookmark that was resolved is thereby replaced.
    private func begin(folder: URL, access: TypstWorkspaceAccess) -> Opened {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            access.release()
            return .failed(.notAFolder)
        }
        guard (try? fileManager.contentsOfDirectory(atPath: folder.path)) != nil else {
            access.release()
            return .failed(.notReadable)
        }
        let resolution = TypstMainFileResolver.resolve(root: folder, chosen: store.record(for: folder)?.mainFile, fileManager: fileManager)
        store.update(folder) { record in
            if let bookmark = access.bookmark { record.bookmark = bookmark }
            if resolution.discardedChoice != nil { record.mainFile = nil }
        }
        let project = TypstProject(folder: folder, access: access, mainFile: resolution.outcome)
        projects.append(project)
        return .opened(project)
    }

    // MARK: Finding

    /// The open project that is exactly `folder`.
    func project(folder url: URL) -> TypstProject? {
        let folder = Self.canonical(url)
        return projects.first { $0.folder == folder }
    }

    /// The open project a file belongs to: the innermost folder that holds it, when projects are nested.
    func project(containing file: URL) -> TypstProject? {
        projects
            .filter { $0.relativePath(of: file) != nil }
            .max { $0.folder.pathComponents.count < $1.folder.pathComponents.count }
    }

    // MARK: Promoting a single file

    enum PromotionFailure: Error, Equatable {
        /// The file is not inside the folder.
        case fileOutsideFolder
        /// The folder is a project already, shown in another tab.
        case folderAlreadyOpen(TypstProject)
        /// The file cannot be the main file (not a Typst document).
        case notAMainFile
        case folderFailed(Failure)
    }

    /// Makes the project of `folder` out of a tab that shows the single file `file`: the file becomes the main one. The
    /// project is tied to `tabID` of `owner`. Nothing stays open on failure.
    func promote(file: URL, in folder: URL, owner: AnyObject, tabID: UUID) -> Result<TypstProject, PromotionFailure> {
        let probe = Self.canonical(folder)
        guard Self.components(file).count > probe.pathComponents.count,
              Array(Self.components(file).prefix(probe.pathComponents.count)) == probe.pathComponents else { return .failure(.fileOutsideFolder) }
        let project: TypstProject
        switch open(folder: folder) {
        case .failed(let failure): return .failure(.folderFailed(failure))
        case .alreadyOpen(let existing):
            // Open but shown nowhere (its tab went away): this tab can take it over.
            guard existing.owner == nil else { return .failure(.folderAlreadyOpen(existing)) }
            project = existing
        case .opened(let new): project = new
        }
        guard let path = project.relativePath(of: file), setMainFile(path, for: project) else {
            close(project)
            return .failure(.notAMainFile)
        }
        attach(project, owner: owner, tabID: tabID)
        return .success(project)
    }

    // MARK: Showing

    /// `owner` (a window's tab manager) shows `project` in tab `tabID`.
    func attach(_ project: TypstProject, owner: AnyObject, tabID: UUID) {
        project.owner = owner
        project.tabID = tabID
    }

    /// The project is no longer shown anywhere.
    func detach(_ project: TypstProject) {
        project.owner = nil
        project.tabID = nil
    }

    /// The project shown in tab `tabID` of `owner`.
    func project(owner: AnyObject, tabID: UUID) -> TypstProject? {
        projects.first { $0.owner === owner && $0.tabID == tabID }
    }

    // MARK: What the project remembers

    /// What the store holds about the project, if anything.
    func workspace(of project: TypstProject) -> TypstWorkspaceRecord? { store.record(for: project.folder) }

    /// Changes what the store holds about the project.
    func updateWorkspace(of project: TypstProject, _ change: (inout TypstWorkspaceRecord) -> Void) {
        store.update(project.folder, change)
    }

    // MARK: The main file

    /// The reader chose `path` (from the root) as the main file. False, and nothing changes, if it cannot be one.
    @discardableResult
    func setMainFile(_ path: String, for project: TypstProject) -> Bool {
        guard case .resolved(let accepted, .chosen) = TypstMainFileResolver.resolve(root: project.folder, chosen: path, fileManager: fileManager).outcome else {
            return false
        }
        store.update(project.folder) { $0.mainFile = accepted }
        project.mainFile = .resolved(accepted, .chosen)
        return true
    }

    /// Looks for the main file again (files were added, renamed or removed). Returns whether the answer changed.
    @discardableResult
    func refreshMainFile(of project: TypstProject) -> Bool {
        let resolution = TypstMainFileResolver.resolve(root: project.folder, chosen: store.record(for: project.folder)?.mainFile, fileManager: fileManager)
        if resolution.discardedChoice != nil { store.update(project.folder) { $0.mainFile = nil } }
        guard resolution.outcome != project.mainFile else { return false }
        project.mainFile = resolution.outcome
        return true
    }

    // MARK: Closing

    /// Closes the project: its folder's permission is given back, and it can be opened again.
    func close(_ project: TypstProject) {
        guard let index = projects.firstIndex(where: { $0 === project }) else { return }
        projects.remove(at: index)
        project.owner = nil
        project.tabID = nil
        project.access.release()
    }

    // MARK: Paths

    nonisolated static func canonical(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

    nonisolated static func components(_ url: URL) -> [String] { canonical(url).pathComponents }
}
