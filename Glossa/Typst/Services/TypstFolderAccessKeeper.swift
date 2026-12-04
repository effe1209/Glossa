//
//  TypstFolderAccessKeeper.swift
//  Glossa
//
//  The sandbox gives the app the one file the reader opened, not the folder around it; pictures copied next to a document
//  and the PDF exported beside it need that folder. The reader allows it once, in a panel; the bookmark of that folder is
//  kept (`TypstFolderGrants`) and, the next time a document of that folder is open, the permission is opened again from
//  it with no panel (`TypstWorkspaceAccess`). A grant that no longer works (the folder moved or went away, the system
//  took the permission back) is dropped, so the reader is asked again instead of failing quietly.
//

import Foundation

/// Folder → bookmark, kept between launches.
final class TypstFolderGrants: @unchecked Sendable {
    private let load: () -> [String: Data]
    private let store: ([String: Data]) -> Void
    private let lock = NSLock()
    private var grants: [String: Data]

    init(load: @escaping () -> [String: Data], store: @escaping ([String: Data]) -> Void) {
        self.load = load
        self.store = store
        grants = load()
    }

    /// Kept only while the process runs: what a tab gets before the host gives it the real one, and what tests use.
    static func inMemory() -> TypstFolderGrants {
        var kept: [String: Data] = [:]
        return TypstFolderGrants(load: { kept }, store: { kept = $0 })
    }

    static func defaults(_ defaults: UserDefaults, key: String = "glossa.typst.folderGrants.v1") -> TypstFolderGrants {
        TypstFolderGrants(load: { defaults.dictionary(forKey: key) as? [String: Data] ?? [:] },
                          store: { defaults.set($0, forKey: key) })
    }

    /// The nearest folder at or above `url` that has a grant: its path and bookmark.
    func grant(covering url: URL) -> (folder: String, bookmark: Data)? {
        let path = Self.key(url)
        lock.lock(); defer { lock.unlock() }
        return grants
            .filter { path == $0.key || path.hasPrefix($0.key == "/" ? "/" : $0.key + "/") }
            .max { $0.key.count < $1.key.count }
            .map { ($0.key, $0.value) }
    }

    func save(folder: URL, bookmark: Data) {
        lock.lock(); defer { lock.unlock() }
        grants[Self.key(folder)] = bookmark
        store(grants)
    }

    func remove(folder path: String) {
        lock.lock(); defer { lock.unlock() }
        guard grants.removeValue(forKey: path) != nil else { return }
        store(grants)
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
}

/// Holds the permission for the folder of one document, for as long as the tab lives.
@MainActor
final class TypstFolderAccessKeeper {
    private let grants: TypstFolderGrants
    private let scope: TypstWorkspaceAccess.Scope
    private(set) var access: TypstWorkspaceAccess?

    init(grants: TypstFolderGrants = .inMemory(), scope: TypstWorkspaceAccess.Scope = .system) {
        self.grants = grants
        self.scope = scope
    }

    /// Whether the permission held covers `url`.
    func covers(_ url: URL) -> Bool { access?.isOpen == true && access?.covers(url) == true }

    /// Opens again, from a remembered grant, the permission for the folder of the document at `documentURL`; nothing
    /// is asked. Returns whether the folder is now usable. A grant that does not work any more is forgotten.
    @discardableResult
    func restore(for documentURL: URL) -> Bool {
        let folder = documentURL.deletingLastPathComponent()
        if covers(folder) { return true }
        guard let grant = grants.grant(covering: folder) else { return false }
        switch TypstWorkspaceAccess.open(bookmark: grant.bookmark, scope: scope) {
        case .success(let opened):
            guard opened.access.covers(folder) else {
                opened.access.release()
                return false
            }
            if let fresh = opened.refreshedBookmark { grants.save(folder: opened.access.folder, bookmark: fresh) }
            hold(opened.access)
            return true
        case .failure:
            grants.remove(folder: grant.folder)
            return false
        }
    }

    /// The reader allowed `folder` in a panel: its permission is held from now on and remembered for next time.
    func adopt(_ folder: URL) {
        let new = TypstWorkspaceAccess(folder: folder, scope: scope)
        if let bookmark = new.bookmark { grants.save(folder: folder, bookmark: bookmark) }
        hold(new)
    }

    /// Gives the permission back.
    func release() {
        access?.release()
        access = nil
    }

    private func hold(_ new: TypstWorkspaceAccess) {
        let old = access
        access = new
        old?.release()
    }
}
