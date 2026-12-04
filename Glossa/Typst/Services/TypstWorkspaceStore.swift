//
//  TypstWorkspaceStore.swift
//  Glossa
//
//  What a Typst project folder remembers between launches, kept by the folder's canonical path: the bookmark that finds
//  the folder again, the file chosen as the main one, the files open and the one in front, where the cursor and the
//  preview were in each, and how the tab was laid out. The hundred projects used last are kept.
//
//  It is one JSON document under one key, with a version. A document from an older build (fewer fields) reads with the
//  missing ones empty; fields a newer build added are ignored when reading; a document of a newer version is read and
//  never written over; one that cannot be read at all is set aside under another key and the store starts empty. The
//  place it lives is handed in, so tests never touch the reader's preferences.
//

import Foundation

/// Where the store keeps its document: `UserDefaults` in the app, memory in tests.
protocol TypstWorkspaceStorage {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

extension UserDefaults: TypstWorkspaceStorage {
    func set(_ data: Data?, forKey key: String) {
        if let data { set(data as Any, forKey: key) } else { removeObject(forKey: key) }
    }
}

/// What one project remembers.
struct TypstWorkspaceRecord: Codable, Equatable {
    /// Where the reader was in one file of the project.
    struct FileState: Codable, Equatable {
        /// The cursor, in UTF-16 units of the source.
        var cursorOffset: Int?
        var previewPage: Int?
        var previewX: Double?
        var previewY: Double?
        var previewScale: Double?
        var previewIsAutoScaling: Bool?

        init(cursorOffset: Int? = nil, previewPage: Int? = nil, previewX: Double? = nil, previewY: Double? = nil,
             previewScale: Double? = nil, previewIsAutoScaling: Bool? = nil) {
            self.cursorOffset = cursorOffset
            self.previewPage = previewPage
            self.previewX = previewX
            self.previewY = previewY
            self.previewScale = previewScale
            self.previewIsAutoScaling = previewIsAutoScaling
        }
    }

    /// The bookmark that finds the folder again.
    var bookmark: Data?
    /// The main file the reader chose, from the project's root; nil leaves it to `TypstMainFileResolver`.
    var mainFile: String?
    /// The files open, in order, from the root.
    var openFiles: [String]
    var activeFile: String?
    var files: [String: FileState]
    /// `TypstTabLayout` by name, the share of the width the source has, and the explorer's width and visibility.
    var layout: String?
    var sourceFraction: Double?
    var explorerWidth: Double?
    var explorerIsVisible: Bool?
    var lastOpened: Date

    init(bookmark: Data? = nil, mainFile: String? = nil, openFiles: [String] = [], activeFile: String? = nil,
         files: [String: FileState] = [:], layout: String? = nil, sourceFraction: Double? = nil,
         explorerWidth: Double? = nil, explorerIsVisible: Bool? = nil, lastOpened: Date = Date()) {
        self.bookmark = bookmark
        self.mainFile = mainFile
        self.openFiles = openFiles
        self.activeFile = activeFile
        self.files = files
        self.layout = layout
        self.sourceFraction = sourceFraction
        self.explorerWidth = explorerWidth
        self.explorerIsVisible = explorerIsVisible
        self.lastOpened = lastOpened
    }

    // Written by hand so that a field missing from an older document is empty, not an error.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        bookmark = try values.decodeIfPresent(Data.self, forKey: .bookmark)
        mainFile = try values.decodeIfPresent(String.self, forKey: .mainFile)
        openFiles = try values.decodeIfPresent([String].self, forKey: .openFiles) ?? []
        activeFile = try values.decodeIfPresent(String.self, forKey: .activeFile)
        files = try values.decodeIfPresent([String: FileState].self, forKey: .files) ?? [:]
        layout = try values.decodeIfPresent(String.self, forKey: .layout)
        sourceFraction = try values.decodeIfPresent(Double.self, forKey: .sourceFraction)
        explorerWidth = try values.decodeIfPresent(Double.self, forKey: .explorerWidth)
        explorerIsVisible = try values.decodeIfPresent(Bool.self, forKey: .explorerIsVisible)
        lastOpened = try values.decodeIfPresent(Date.self, forKey: .lastOpened) ?? Date(timeIntervalSince1970: 0)
    }
}

final class TypstWorkspaceStore: @unchecked Sendable {
    static let key = "glossa.typst.workspaces.v1"
    static let currentVersion = 1
    static let capacity = 100

    private struct Entry: Codable {
        var path: String
        var record: TypstWorkspaceRecord
    }

    private struct Document: Codable {
        var version: Int
        /// Least recently used first.
        var entries: [Entry]
    }

    /// What was found in storage.
    enum Health: Equatable {
        case fresh
        case ok
        /// Written by a newer version: read, never overwritten.
        case newer
        /// Could not be read: kept apart under `unreadableKey`, and the store started empty.
        case unreadable
    }

    static var unreadableKey: String { key + ".unreadable" }

    private let storage: TypstWorkspaceStorage
    private let capacity: Int
    private let lock = NSLock()
    private var entries: [Entry]
    let health: Health

    init(storage: TypstWorkspaceStorage, capacity: Int = TypstWorkspaceStore.capacity) {
        self.storage = storage
        self.capacity = capacity
        guard let data = storage.data(forKey: Self.key) else {
            entries = []
            health = .fresh
            return
        }
        // The version is looked at first, so a newer document that this build cannot fully decode is still never overwritten.
        struct Header: Decodable { var version: Int }
        if let header = try? JSONDecoder.workspace.decode(Header.self, from: data) {
            if header.version > Self.currentVersion {
                entries = (try? JSONDecoder.workspace.decode(Document.self, from: data))?.entries ?? []
                health = .newer
                return
            }
            if let document = try? JSONDecoder.workspace.decode(Document.self, from: data) {
                entries = document.entries
                health = .ok
                return
            }
        }
        storage.set(data, forKey: Self.unreadableKey)
        entries = []
        health = .unreadable
    }

    /// The canonical path a folder is kept under: links resolved, so the same folder reached two ways is one project.
    static func key(for folder: URL) -> String { folder.standardizedFileURL.resolvingSymlinksInPath().path }

    /// What is remembered about the project in `folder`.
    func record(for folder: URL) -> TypstWorkspaceRecord? {
        let path = Self.key(for: folder)
        lock.lock(); defer { lock.unlock() }
        return entries.first { $0.path == path }?.record
    }

    /// Changes what is remembered about `folder` (starting from nothing when it is new), makes it the most recently used,
    /// and saves.
    @discardableResult
    func update(_ folder: URL, now: Date = Date(), _ change: (inout TypstWorkspaceRecord) -> Void) -> TypstWorkspaceRecord {
        let path = Self.key(for: folder)
        lock.lock(); defer { lock.unlock() }
        var record = TypstWorkspaceRecord(lastOpened: now)
        if let index = entries.firstIndex(where: { $0.path == path }) {
            record = entries.remove(at: index).record
        }
        change(&record)
        record.lastOpened = now
        entries.append(Entry(path: path, record: record))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        save()
        return record
    }

    /// Forgets the project in `folder`.
    func remove(_ folder: URL) {
        let path = Self.key(for: folder)
        lock.lock(); defer { lock.unlock() }
        guard let index = entries.firstIndex(where: { $0.path == path }) else { return }
        entries.remove(at: index)
        save()
    }

    /// The projects remembered, the most recently used first.
    func projects() -> [(path: String, record: TypstWorkspaceRecord)] {
        lock.lock(); defer { lock.unlock() }
        return entries.reversed().map { ($0.path, $0.record) }
    }

    private func save() {
        // A document of a newer version is not overwritten with an older shape.
        guard health != .newer else { return }
        guard let data = try? JSONEncoder.workspace.encode(Document(version: Self.currentVersion, entries: entries)) else { return }
        storage.set(data, forKey: Self.key)
    }
}

private extension JSONEncoder {
    static var workspace: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var workspace: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
