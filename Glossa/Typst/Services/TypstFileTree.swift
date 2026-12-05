//
//  TypstFileTree.swift
//  Glossa
//
//  What the explorer shows of a project folder: one folder's entries at a time (the tree is read as the reader opens
//  folders, so a large project costs nothing until it is looked at). Folders come first, then files, each group in the
//  order Finder uses for names with numbers. Hidden files are left out. A link is shown, but never followed into a
//  folder (a link back up the tree would never end), and one that points out of the project, or at nothing, is marked
//  and cannot be opened: Typst may not read outside the project either. Every path is from the project's root with `/`.
//

import Foundation

struct TypstFileNode: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case folder, typst, image, bibliography, data, font, pdf, text, other
    }

    enum Link: Equatable, Sendable {
        case none
        /// A link to something inside the project.
        case inside
        /// A link to something outside the project.
        case outside
        /// A link to nothing.
        case broken
    }

    /// From the project's root.
    let path: String
    let name: String
    let kind: Kind
    let link: Link

    var id: String { path }
    var isFolder: Bool { kind == .folder }
    /// A folder the explorer can open: a link to a folder is shown but not entered.
    var isExpandable: Bool { kind == .folder && link == .none }
    /// Whether the file can be opened in the editor (a Typst file or other text, and reachable inside the project).
    var isEditable: Bool { (kind == .typst || kind == .bibliography || kind == .data || kind == .text) && link != .outside && link != .broken }
    /// Whether the file is a picture the explorer can show (reachable inside the project).
    var isViewableImage: Bool { kind == .image && link != .outside && link != .broken }
    var isTypst: Bool { kind == .typst }

    /// The kind of a file by its extension.
    static func kind(ofFileNamed name: String) -> Kind {
        switch (name as NSString).pathExtension.lowercased() {
        case "typ": .typst
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "tiff", "tif", "bmp", "heic": .image
        case "bib": .bibliography
        case "json", "csv", "toml", "yml", "yaml", "xml", "cbor": .data
        case "ttf", "otf", "ttc", "woff", "woff2": .font
        case "pdf": .pdf
        case "txt", "md", "markdown": .text
        default: .other
        }
    }
}

enum TypstFileTree {
    /// The entries of the folder at `directory` ("" for the root), in display order. Empty when the folder cannot be
    /// read, or when `directory` is not a place inside the project.
    static func children(of directory: String, in root: URL, fileManager: FileManager = .default) -> [TypstFileNode] {
        let parts = directory.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        // A name that starts with a dot is hidden, and `.` and `..` are among them: no way up the tree, and no hidden folder.
        guard !parts.contains(where: { $0.hasPrefix(".") }) else { return [] }
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let folder = parts.reduce(root) { $0.appendingPathComponent($1) }
        let resolvedFolder = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        guard resolvedFolder.count >= resolvedRoot.count, Array(resolvedFolder.prefix(resolvedRoot.count)) == resolvedRoot else { return [] }

        // A link is never entered, however it is asked for: not the folder itself, nor any folder on the way to it.
        var walked = root
        for part in parts {
            walked = walked.appendingPathComponent(part)
            if (try? walked.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return [] }
        }

        let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        var nodes: [TypstFileNode] = []
        for name in names where !name.hasPrefix(".") {
            let url = folder.appendingPathComponent(name)
            let path = directory.isEmpty ? name : "\(directory)/\(name)"
            let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
            var link = TypstFileNode.Link.none
            var isFolder = false
            if isLink {
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                    isFolder = isDirectory.boolValue
                    let target = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
                    link = target.count >= resolvedRoot.count && Array(target.prefix(resolvedRoot.count)) == resolvedRoot ? .inside : .outside
                } else {
                    link = .broken
                }
            } else {
                isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }
            let kind: TypstFileNode.Kind = isFolder ? .folder : (link == .broken ? .other : TypstFileNode.kind(ofFileNamed: name))
            nodes.append(TypstFileNode(path: path, name: name, kind: kind, link: link))
        }
        return nodes.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Errors and warnings per file, for the badges: the files that point into the project, by path.
    struct Badge: Equatable, Sendable {
        var errors = 0
        var warnings = 0
        var isEmpty: Bool { errors == 0 && warnings == 0 }
    }

    /// The badge of every folder is the sum of what is inside it, so a closed folder still says there is a problem.
    static func badges(files: [String: Badge]) -> [String: Badge] {
        var all = files
        for (path, badge) in files where !badge.isEmpty {
            var parts = path.split(separator: "/").map(String.init)
            parts.removeLast()
            while !parts.isEmpty {
                let folder = parts.joined(separator: "/")
                var total = all[folder] ?? Badge()
                total.errors += badge.errors
                total.warnings += badge.warnings
                all[folder] = total
                parts.removeLast()
            }
        }
        return all
    }
}
