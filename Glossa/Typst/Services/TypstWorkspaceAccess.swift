//
//  TypstWorkspaceAccess.swift
//  Glossa
//
//  The sandbox lets the app into a folder only after the reader has allowed it, and only while the app holds that
//  permission open (a "security scope"). This keeps the permission for one folder open for as long as it is needed and
//  gives it back exactly once, and it makes the bookmark that finds the folder again after a restart, with no panel.
//  Opening from a stored bookmark says why it failed: the folder is gone, or it is there but the permission is not.
//  The system calls are handed in as closures so the rules (balanced open and close, a stale bookmark made anew, the
//  two failures) can be tested outside the sandbox.
//

import Foundation

final class TypstWorkspaceAccess: @unchecked Sendable {
    /// The system calls behind a security scope.
    struct Scope: @unchecked Sendable {
        /// Opens the permission; false if the system did not grant it.
        var start: (URL) -> Bool
        var stop: (URL) -> Void
        /// A bookmark that finds `url` again and carries its permission.
        var mint: (URL) -> Data?
        /// The folder a bookmark points at, and whether the bookmark has gone stale; nil if it cannot be resolved.
        var resolve: (Data) -> (url: URL, isStale: Bool)?
        var exists: (URL) -> Bool
        /// Whether the folder's contents can be listed now.
        var isReadable: (URL) -> Bool

        static let system = Scope(
            start: { $0.startAccessingSecurityScopedResource() },
            stop: { $0.stopAccessingSecurityScopedResource() },
            mint: { try? $0.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) },
            resolve: { data in
                var stale = false
                guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                         relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
                return (url, stale)
            },
            exists: { url in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            },
            isReadable: { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) != nil })
    }

    enum Failure: Error, Equatable {
        /// The bookmark cannot be resolved at all (the folder was removed, or the permission is gone with it).
        case unresolvable
        /// The bookmark resolved, but the folder is not there any more.
        case folderMissing
        /// The folder is there, but the system gives no permission for it: the reader has to allow it again.
        case notPermitted
    }

    let folder: URL
    private let scope: Scope
    private let lock = NSLock()
    private var isHeld: Bool
    private var cachedBookmark: Data?
    private var hasMintedBookmark = false

    /// Opens the permission for `folder`. A folder the app can already reach (not sandboxed, or just chosen in a panel)
    /// is held too: closing a scope that was never opened is skipped.
    init(folder: URL, scope: Scope = .system) {
        self.folder = folder
        self.scope = scope
        self.isHeld = scope.start(folder)
    }

    deinit { release() }

    /// Whether the permission is still held.
    var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return isHeld
    }

    /// Gives the permission back. More calls do nothing.
    func release() {
        lock.lock()
        let wasHeld = isHeld
        isHeld = false
        lock.unlock()
        if wasHeld { scope.stop(folder) }
    }

    /// The bookmark that finds this folder again; minted once, since minting is a round trip to the system.
    var bookmark: Data? {
        lock.lock(); defer { lock.unlock() }
        if !hasMintedBookmark {
            cachedBookmark = scope.mint(folder)
            hasMintedBookmark = true
        }
        return cachedBookmark
    }

    /// Whether `url` is the folder or inside it.
    func covers(_ url: URL) -> Bool {
        let root = Self.components(folder), path = Self.components(url)
        return path.count >= root.count && Array(path.prefix(root.count)) == root
    }

    struct Opened {
        let access: TypstWorkspaceAccess
        /// A new bookmark to store in place of the one resolved, when that one was stale.
        let refreshedBookmark: Data?
    }

    /// Finds the folder again from a stored bookmark and opens its permission.
    static func open(bookmark: Data, scope: Scope = .system) -> Result<Opened, Failure> {
        guard let resolved = scope.resolve(bookmark) else { return .failure(.unresolvable) }
        let access = TypstWorkspaceAccess(folder: resolved.url, scope: scope)
        // The folder is looked for inside the permission: outside it the system may hide it.
        guard scope.exists(resolved.url) else {
            access.release()
            return .failure(.folderMissing)
        }
        // The system may say no to the scope of a folder the app reaches anyway (not sandboxed): what counts is the folder.
        guard access.isOpen || scope.isReadable(resolved.url) else { return .failure(.notPermitted) }
        return .success(Opened(access: access, refreshedBookmark: resolved.isStale ? access.bookmark : nil))
    }

    private static func components(_ url: URL) -> [String] {
        url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    }
}
