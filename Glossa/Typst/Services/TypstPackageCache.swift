//
//  TypstPackageCache.swift
//  Glossa
//
//  What is in the folder where downloaded `@preview` packages are kept (`<cache>/preview/<name>/<version>`): the list, the
//  size of each, taking one away, emptying it. The folder is the app's own, so nothing outside it is ever touched: a name or
//  version that could lead out of it (a slash, `..`), and a link, are refused. Plain file work, no UI.
//

import Foundation

struct TypstPackageCache {
    struct Entry: Identifiable, Equatable {
        let name: String
        let version: String
        let bytes: Int64
        var id: String { "\(name):\(version)" }
        /// How a document writes it.
        var spec: String { "@preview/\(name):\(version)" }
    }

    static let namespace = "preview"

    let root: URL
    private let fileManager: FileManager

    init(root: URL, fileManager: FileManager = .default) {
        self.root = root
        self.fileManager = fileManager
    }

    private var namespaceFolder: URL { root.appendingPathComponent(Self.namespace, isDirectory: true) }

    private func isPlainComponent(_ text: String) -> Bool {
        !text.isEmpty && text != "." && text != ".." && !text.contains("/") && !text.contains("\0")
    }

    private func isFolder(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private func children(of folder: URL) -> [String] {
        ((try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// The bytes the files under `folder` take (links are not followed).
    func size(of folder: URL) -> Int64 {
        guard let walker = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
                                                  options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    /// The packages kept, by name and then by version.
    func entries() -> [Entry] {
        var found: [Entry] = []
        for name in children(of: namespaceFolder) {
            let nameFolder = namespaceFolder.appendingPathComponent(name, isDirectory: true)
            guard isFolder(nameFolder) else { continue }
            for version in children(of: nameFolder) {
                let versionFolder = nameFolder.appendingPathComponent(version, isDirectory: true)
                guard isFolder(versionFolder) else { continue }
                found.append(Entry(name: name, version: version, bytes: size(of: versionFolder)))
            }
        }
        return found.sorted {
            $0.name == $1.name ? $0.version.compare($1.version, options: .numeric) == .orderedAscending : $0.name < $1.name
        }
    }

    /// Everything the cache holds, in bytes (what an emptying would free).
    func totalBytes() -> Int64 { size(of: root) }

    /// Takes one package away. False when it is not there or the name leads out of the cache.
    @discardableResult
    func remove(name: String, version: String) -> Bool {
        guard isPlainComponent(name), isPlainComponent(version) else { return false }
        let nameFolder = namespaceFolder.appendingPathComponent(name, isDirectory: true)
        let versionFolder = nameFolder.appendingPathComponent(version, isDirectory: true)
        guard isFolder(versionFolder), (try? fileManager.removeItem(at: versionFolder)) != nil else { return false }
        // A package with no version left is no package.
        if children(of: nameFolder).isEmpty { try? fileManager.removeItem(at: nameFolder) }
        return true
    }

    @discardableResult
    func remove(_ entry: Entry) -> Bool { remove(name: entry.name, version: entry.version) }

    /// Empties the cache: everything in the folder goes (it is the app's own). Returns the bytes freed.
    @discardableResult
    func clear() -> Int64 {
        let before = totalBytes()
        for child in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [] {
            try? fileManager.removeItem(at: root.appendingPathComponent(child))
        }
        return before - totalBytes()
    }
}
