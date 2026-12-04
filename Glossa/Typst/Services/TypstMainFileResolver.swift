//
//  TypstMainFileResolver.swift
//  Glossa
//
//  Which file of a project folder is the one Typst compiles. In this order: the file the reader chose before (if it
//  is still there); `main.typ` at the root; the `entrypoint` of a `typst.toml` at the root (a template or a package);
//  the only `.typ` at the root; else the reader is asked, with the candidates. Everything is said as a path from the
//  root with `/` between folders. A path that leaves the root (`..`, or a link to somewhere else) is never taken: the
//  project is the folder, and Typst may not read outside it.
//

import Foundation

enum TypstMainFileResolver {
    enum Reason: Equatable {
        /// The reader chose it, and it is still there.
        case chosen
        case mainTyp
        /// Named by `entrypoint` in `typst.toml`.
        case manifest
        /// The only Typst file at the root.
        case onlyDocument
    }

    enum Outcome: Equatable {
        case resolved(String, Reason)
        /// More than one could be it (or none is at the root): the reader chooses among these.
        case choose([String])
        /// There is no Typst file in the folder.
        case none
    }

    struct Resolution: Equatable {
        let outcome: Outcome
        /// The choice that was remembered but is not usable now (deleted, renamed, not a Typst file, outside the folder): it
        /// should be forgotten.
        let discardedChoice: String?
    }

    /// How deep, and how many files, the search for candidates goes when the root holds none.
    static let searchDepth = 3
    static let candidateLimit = 200

    static func resolve(root: URL, chosen: String? = nil, fileManager: FileManager = .default) -> Resolution {
        let folder = Folder(root: root, fileManager: fileManager)

        var discarded: String?
        if let chosen {
            let path = normalized(chosen)
            if folder.isDocument(path) { return Resolution(outcome: .resolved(path, .chosen), discardedChoice: nil) }
            discarded = chosen
        }
        func result(_ outcome: Outcome) -> Resolution { Resolution(outcome: outcome, discardedChoice: discarded) }

        let atRoot = folder.documents(in: "")
        if atRoot.contains("main.typ") { return result(.resolved("main.typ", .mainTyp)) }

        if let entry = folder.manifestEntrypoint().map(normalized), folder.isDocument(entry) { return result(.resolved(entry, .manifest)) }

        if atRoot.count == 1 { return result(.resolved(atRoot[0], .onlyDocument)) }
        if atRoot.count > 1 { return result(.choose(atRoot)) }

        let deeper = folder.searchDocuments()
        return result(deeper.isEmpty ? .none : .choose(deeper))
    }

    /// `./a//b.typ` as `a/b.typ`.
    private static func normalized(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }.joined(separator: "/")
    }

    // MARK: The folder

    /// Looks at the files of the project folder, never outside it.
    private struct Folder {
        let root: URL
        let fileManager: FileManager
        private let resolvedRoot: URL

        init(root: URL, fileManager: FileManager) {
            self.root = root
            self.fileManager = fileManager
            resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        }

        /// Whether `path` names a Typst file that is in the folder: it exists, is a file, is not hidden, and (links
        /// resolved) is inside the root.
        func isDocument(_ path: String) -> Bool {
            guard !path.isEmpty, !path.hasPrefix("/") else { return false }
            let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard !parts.isEmpty, !parts.contains(".."), !parts.contains("."), !parts.contains(where: { $0.hasPrefix(".") }) else { return false }
            guard parts.last!.lowercased().hasSuffix(".typ") else { return false }
            let url = parts.reduce(root) { $0.appendingPathComponent($1) }
            return isFileInsideRoot(url)
        }

        private func isFileInsideRoot(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            // `fileExists` follows links: a link to a missing file is not a file.
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return false }
            let target = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            let base = resolvedRoot.pathComponents
            return target.count > base.count && Array(target.prefix(base.count)) == base
        }

        /// The Typst files directly in `directory` (a path from the root, "" for the root), sorted, as paths from the root.
        func documents(in directory: String) -> [String] {
            let url = directory.isEmpty ? root : directory.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
            let names = (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []
            return names
                .filter { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".typ") }
                .map { directory.isEmpty ? $0 : "\(directory)/\($0)" }
                .filter(isDocument)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        /// Typst files in the subfolders, to offer when the root has none. Hidden folders and links to folders are not entered.
        func searchDocuments() -> [String] {
            var found: [String] = []
            func walk(_ directory: String, depth: Int) {
                guard depth <= TypstMainFileResolver.searchDepth, found.count < TypstMainFileResolver.candidateLimit else { return }
                let url = directory.isEmpty ? root : directory.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
                let names = ((try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                var subfolders: [String] = []
                for name in names where !name.hasPrefix(".") {
                    let path = directory.isEmpty ? name : "\(directory)/\(name)"
                    let child = url.appendingPathComponent(name)
                    // The link itself is looked at, not what it points to: a link to a folder is not entered.
                    let isFolder = (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                    if isFolder { subfolders.append(path) } else if isDocument(path) { found.append(path) }
                }
                for sub in subfolders { walk(sub, depth: depth + 1) }
            }
            walk("", depth: 0)
            return Array(found.prefix(TypstMainFileResolver.candidateLimit))
        }

        /// `entrypoint` of `typst.toml` at the root, from its `[package]` or `[template]` table.
        func manifestEntrypoint() -> String? {
            let manifest = root.appendingPathComponent("typst.toml")
            guard let data = fileManager.contents(atPath: manifest.path), let text = String(data: data, encoding: .utf8) else { return nil }
            return TypstMainFileResolver.entrypoint(inManifest: text)
        }
    }

    /// The `entrypoint` of a `typst.toml`: the key in the `[package]` table, or in `[template]` when there is none there.
    /// Only what the manifest format allows is understood: a basic or literal string on one line.
    static func entrypoint(inManifest text: String) -> String? {
        var table = ""
        var found: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let header = line.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespaces)
                table = header.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard line.hasPrefix("entrypoint"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard key == "entrypoint", let value = stringValue(String(line[line.index(after: equals)...])) else { continue }
            if found[table] == nil { found[table] = value }
        }
        return found["package"] ?? found["template"]
    }

    /// The string a TOML value is, when it begins with one (`"a.typ"`, `'a.typ'`), ignoring a comment after it.
    private static func stringValue(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard let quote = value.first, quote == "\"" || quote == "'" else { return nil }
        var result = ""
        var index = value.index(after: value.startIndex)
        while index < value.endIndex {
            let character = value[index]
            if character == quote { return result.isEmpty ? nil : result }
            if quote == "\"", character == "\\" {
                index = value.index(after: index)
                guard index < value.endIndex else { return nil }
                switch value[index] {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                default: return nil   // an escape that a path does not need: not understood
                }
            } else {
                result.append(character)
            }
            index = value.index(after: index)
        }
        return nil
    }
}
