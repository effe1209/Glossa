//
//  TypstReferenceUpdate.swift
//  Glossa
//
//  What a rename or a move of a project file asks of the other files: the plan (which paths of which files change, and
//  to what), a text the reader can read before agreeing, and the part of the work that touches the disk. The plan is made
//  before anything moves, from the text each file has now (an open file's text may hold changes not saved yet), and applied
//  after the move: a file that is not open is written back, one that is open is left to the caller, who changes its buffer
//  so the change can be undone.
//

import Foundation

struct TypstReferenceUpdate {
    /// One file whose paths change: where it was and where it is after the move, and the rewritten text.
    struct FileChange: Equatable {
        let oldPath: String
        let newPath: String
        let outcome: TypstReferenceRewriter.Outcome
    }

    let files: [FileChange]
    /// The path of the thing that moves, from the root, and where it goes.
    let from: String
    let to: String

    var isEmpty: Bool { files.isEmpty }
    var referenceCount: Int { files.reduce(0) { $0 + $1.outcome.changes.count } }

    /// Where `path` is after `from` moves to `to` (the file itself, or a file inside the folder), nil when it does not move.
    static func moved(_ path: String, from: String, to: String) -> String? {
        if path == from { return to }
        if path.hasPrefix(from + "/") { return to + String(path.dropFirst(from.count)) }
        return nil
    }

    /// The plan for moving `from` to `to`. `files` are the Typst files of the project (paths from the root), `textOf` their
    /// text now (nil: leave it out), `exists` whether a path names something now.
    static func plan(files: [String], from: String, to: String, textOf: (String) -> String?, exists: (String) -> Bool) -> TypstReferenceUpdate {
        var changes: [FileChange] = []
        for path in files.sorted() {
            guard let text = textOf(path) else { continue }
            let newPath = moved(path, from: from, to: to) ?? path
            let outcome = TypstReferenceRewriter.rewrite(text, at: path, movedTo: newPath,
                                                         mapping: { moved($0, from: from, to: to) }, exists: exists)
            if !outcome.changes.isEmpty { changes.append(FileChange(oldPath: path, newPath: newPath, outcome: outcome)) }
        }
        return TypstReferenceUpdate(files: changes, from: from, to: to)
    }

    /// The Typst files under `root` (paths from it): hidden ones and folders are skipped, links are not followed, and at most
    /// `limit` are listed.
    static func typstFiles(under root: URL, limit: Int = 5000) -> [String] {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let base = root.pathComponents.count
        var result: [String] = []
        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "typ" else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            result.append(url.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/"))
            if result.count >= limit { break }
        }
        return result
    }

    /// What the reader reads before agreeing: how many paths in how many files, and the first few.
    func summary(limit: Int = 8) -> String {
        let fileWord = files.count == 1 ? "file" : "files"
        let refWord = referenceCount == 1 ? "path" : "paths"
        var lines = ["\(referenceCount) \(refWord) in \(files.count) \(fileWord) would change:"]
        var shown = 0
        outer: for file in files {
            for change in file.outcome.changes {
                if shown == limit { break outer }
                lines.append("• \(file.newPath), line \(change.line + 1): \(change.old) → \(change.new)")
                shown += 1
            }
        }
        if referenceCount > shown { lines.append("… and \(referenceCount - shown) more") }
        return lines.joined(separator: "\n")
    }

    /// Writes the new text of every file in the plan that `isOpen` does not name, at its place after the move. Returns the
    /// paths that could not be written.
    @discardableResult
    func writeClosedFiles(under root: URL, isOpen: (String) -> Bool) -> [String] {
        var failed: [String] = []
        for file in files where !isOpen(file.oldPath) {
            let url = file.newPath.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
            do { try Data(file.outcome.text.utf8).write(to: url, options: .atomic) } catch { failed.append(file.newPath) }
        }
        return failed
    }
}
