//
//  TypstUserFontFolders.swift
//  Glossa
//
//  Folders of fonts the reader added in Settings, so documents can use fonts that are installed on the Mac but that the
//  sandbox keeps out of reach (`~/Library/Fonts`, a design library, a shared drive). Adding a folder is the permission:
//  the panel the reader chose it in grants it, a bookmark finds it again after a restart, and the permission is held open
//  while the app runs (a font is read when a document uses it, not only when the folders are scanned). A folder that has
//  gone, or whose permission was lost, is kept in the list and shown as such, and is left out of what the compiler reads.
//

import Foundation

/// The folders the compiler adds to its fonts, and what they held when they were read (so a changed folder makes a new engine).
struct TypstUserFonts: Equatable, Sendable {
    var folders: [URL]
    var signature: String
    static let none = TypstUserFonts(folders: [], signature: "")
}

final class TypstUserFontFolders: @unchecked Sendable {
    struct Stored: Codable, Equatable {
        var path: String
        var bookmark: Data?
    }

    enum Status: Equatable {
        case available
        /// The folder is not there any more.
        case missing
        /// It is there but the permission was lost: the reader has to add it again.
        case needsPermission
    }

    struct Folder: Identifiable, Equatable {
        let url: URL
        let status: Status
        var id: String { url.path }
    }

    static let shared = TypstUserFontFolders()
    static let storageKey = "glossa.typst.userFontFolders"
    /// Posted when a folder is added or removed: open Typst tabs make their compiler again.
    static let changedNotification = Notification.Name("glossa.typst.fontFoldersChanged")

    private let defaults: UserDefaults
    private let scope: TypstWorkspaceAccess.Scope
    private let lock = NSLock()
    private var held: [String: TypstWorkspaceAccess] = [:]

    init(defaults: UserDefaults = .standard, scope: TypstWorkspaceAccess.Scope = .system) {
        self.defaults = defaults
        self.scope = scope
    }

    // MARK: Stored list

    private var stored: [Stored] {
        get {
            guard let data = defaults.data(forKey: Self.storageKey) else { return [] }
            return (try? JSONDecoder().decode([Stored].self, from: data)) ?? []
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.storageKey)
        }
    }

    private static func canonical(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    // MARK: Adding and removing

    /// Adds the folder the reader chose (`url` carries the permission of the panel). False when it is already in the list.
    @discardableResult
    func add(_ url: URL) -> Bool {
        let key = Self.canonical(url)
        lock.lock()
        var list = stored
        guard !list.contains(where: { Self.canonical(URL(fileURLWithPath: $0.path)) == key }) else { lock.unlock(); return false }
        let access = TypstWorkspaceAccess(folder: url, scope: scope)
        list.append(Stored(path: key, bookmark: access.bookmark))
        held[key] = access
        stored = list
        lock.unlock()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        return true
    }

    func remove(path: String) {
        let key = Self.canonical(URL(fileURLWithPath: path))
        lock.lock()
        held.removeValue(forKey: key)?.release()
        stored = stored.filter { Self.canonical(URL(fileURLWithPath: $0.path)) != key }
        lock.unlock()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    // MARK: Reading

    /// The folders in the order they were added, each with whether it can be read now. Opens the permission of those not open yet.
    func folders() -> [Folder] {
        lock.lock(); defer { lock.unlock() }
        var list = stored
        var result: [Folder] = []
        var changed = false
        for index in list.indices {
            let record = list[index]
            let key = Self.canonical(URL(fileURLWithPath: record.path))
            if let access = held[key] {
                result.append(Folder(url: access.folder, status: scope.exists(access.folder) ? .available : .missing))
                continue
            }
            guard let bookmark = record.bookmark else {
                // No bookmark could be made (the app is not sandboxed): the path itself.
                let url = URL(fileURLWithPath: record.path)
                result.append(Folder(url: url, status: scope.exists(url) ? (scope.isReadable(url) ? .available : .needsPermission) : .missing))
                continue
            }
            switch TypstWorkspaceAccess.open(bookmark: bookmark, scope: scope) {
            case .success(let opened):
                held[key] = opened.access
                if let fresh = opened.refreshedBookmark { list[index].bookmark = fresh; changed = true }
                result.append(Folder(url: opened.access.folder, status: .available))
            case .failure(let failure):
                result.append(Folder(url: URL(fileURLWithPath: record.path), status: failure == .notPermitted ? .needsPermission : .missing))
            }
        }
        if changed { stored = list }
        return result
    }

    /// What the compiler adds: the folders that can be read, with what they held.
    func fonts() -> TypstUserFonts {
        let usable = folders().filter { $0.status == .available }.map(\.url)
        let signature = usable.map { "\($0.path)\n\(TypstProjectFonts.signature(of: $0))" }.joined(separator: "\n--\n")
        return TypstUserFonts(folders: usable, signature: signature)
    }
}
