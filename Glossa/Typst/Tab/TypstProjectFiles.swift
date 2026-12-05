//
//  TypstProjectFiles.swift
//  Glossa
//
//  The files of a Typst project that are open for editing in one tab: the main file (always, the tab's own document) and
//  the others the reader opened from the explorer, in the order they were opened, with the one being edited. Every file is
//  a `TypstBuffer`, so each keeps its own text, undo history and cursor. A file is named by its path from the project's
//  root with `/` between folders. Only a text file inside the folder can be opened: not a hidden one, not one a link
//  leads out of the folder to, not a picture or a PDF.
//

import Foundation
import Observation

@MainActor
@Observable
final class TypstProjectFiles {
    enum OpenFailure: Error, Equatable {
        /// Not a file of the project the reader may edit: outside the folder, hidden, a folder, or missing.
        case notInProject
        /// A file that is not text (a picture, a font, a PDF).
        case notText
        case unreadable
    }

    /// The project's folder, links resolved.
    let root: URL
    /// The file compiled, from the root. Always open, and never closed.
    let main: String
    /// The open files, in the order they were opened (the main file first).
    private(set) var order: [String]
    private var buffers: [String: TypstBuffer]
    /// The file in the first (left) column.
    private(set) var primary: String
    /// The file in the second column, when the reader split the editor: an open file other than `primary`.
    private(set) var secondary: String?
    /// Whether the reader is working in the second column: the one last clicked is the active one.
    private(set) var focusesSecondary = false

    /// The file being edited: the one in the active column.
    var active: String { focusesSecondary ? (secondary ?? primary) : primary }

    init(root: URL, main: String, mainBuffer: TypstBuffer) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.main = main
        order = [main]
        buffers = [main: mainBuffer]
        primary = main
    }

    func buffer(for path: String) -> TypstBuffer? { buffers[path] }

    var activeBuffer: TypstBuffer { buffers[active]! }

    /// The open buffers, in order.
    var openBuffers: [(path: String, buffer: TypstBuffer)] { order.compactMap { path in buffers[path].map { (path, $0) } } }

    /// Paths of the files with unsaved changes.
    var dirtyPaths: [String] { order.filter { buffers[$0]?.isDirty == true } }

    func url(for path: String) -> URL { path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) } }

    /// The path of `url` from the root, when it lies inside the folder.
    func path(of url: URL) -> String? {
        let target = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let base = root.pathComponents
        guard target.count > base.count, Array(target.prefix(base.count)) == base else { return nil }
        return target[base.count...].joined(separator: "/")
    }

    /// Whether `path` names a file the reader can open for editing.
    func isOpenable(_ path: String) -> Bool { check(path) == nil }

    private func check(_ path: String) -> OpenFailure? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !path.hasPrefix("/"), !parts.contains(where: { $0.hasPrefix(".") }) else { return .notInProject }
        let url = self.url(for: parts.joined(separator: "/"))
        var isDirectory: ObjCBool = false
        // `fileExists` follows links: a link to nothing is not a file.
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              self.path(of: url) != nil else { return .notInProject }
        return nil
    }

    /// Opens the file (reading it unless it is open) and returns its buffer; `activate` selects it. `onOpen` runs for a buffer
    /// that was just read, so the tab can wire it in before anything else sees it.
    @discardableResult
    func open(_ path: String, onOpen: (String, TypstBuffer) -> Void = { _, _ in }) -> Result<TypstBuffer, OpenFailure> {
        let path = Self.normalized(path)
        if let existing = buffers[path] { return .success(existing) }
        if let failure = check(path) { return .failure(failure) }
        let buffer: TypstBuffer
        do {
            buffer = try TypstBuffer(contentsOf: url(for: path))
        } catch let error as TypstBuffer.LoadError where error == .notText {
            return .failure(.notText)
        } catch {
            return .failure(.unreadable)
        }
        buffers[path] = buffer
        order.append(path)
        onOpen(path, buffer)
        return .success(buffer)
    }

    /// Makes `path` the file being edited, if it is open.
    @discardableResult
    func activate(_ path: String) -> Bool {
        let path = Self.normalized(path)
        guard buffers[path] != nil else { return false }
        // The file goes in the active column; if it was in the other one, the two change places.
        let previous = active
        if focusesSecondary, secondary != nil {
            if primary == path { primary = previous }
            secondary = path
        } else {
            if secondary == path { secondary = previous }
            primary = path
        }
        return true
    }

    /// Splits the editor: `path` (an open file other than the one being edited) goes in the second column.
    @discardableResult
    func openToSide(_ path: String) -> Bool {
        let path = Self.normalized(path)
        guard buffers[path] != nil, order.count > 1 else { return false }
        secondary = path == primary ? neighbor(by: 1) : path
        return true
    }

    /// Splits the editor with a file that is already open: the one after the file being edited.
    @discardableResult
    func splitEditor() -> Bool { openToSide(neighbor(by: 1)) }

    /// Back to one column.
    func closeSplit() {
        // The file the reader was working in stays.
        primary = active
        secondary = nil
        focusesSecondary = false
    }

    /// The reader clicked into a column: it becomes the active one. Ignored for the second while there is none.
    func focus(second: Bool) { focusesSecondary = second && secondary != nil }

    /// Closes a file. The main file stays, and so does one with unsaved changes (the caller asks the reader first and
    /// saves or `discard`s it). When the file being edited closes, the one opened before it takes over.
    @discardableResult
    func close(_ path: String) -> Bool {
        let path = Self.normalized(path)
        guard path != main, let buffer = buffers[path], !buffer.isDirty, let index = order.firstIndex(of: path) else { return false }
        remove(path, at: index)
        return true
    }

    /// What each tab says: the file's name, and its folder after it when another open file has the same name.
    static func tabTitles(for paths: [String]) -> [String] {
        func name(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }
        let counts = Dictionary(paths.map { (name($0), 1) }, uniquingKeysWith: +)
        return paths.map { path in
            guard counts[name(path), default: 0] > 1 else { return name(path) }
            let folder = path.split(separator: "/").dropLast().joined(separator: "/")
            return folder.isEmpty ? name(path) : "\(name(path)) · \(folder)"
        }
    }

    /// Moves the open file `path` to position `index` of the tabs. The main file stays first, and nothing goes before it.
    @discardableResult
    func move(_ path: String, to index: Int) -> Bool {
        let path = Self.normalized(path)
        guard path != main, let from = order.firstIndex(of: path), order.count > 2 else { return false }
        let target = min(max(index, 1), order.count - 1)
        guard target != from else { return false }
        order.remove(at: from)
        order.insert(path, at: target)
        return true
    }

    /// The file `step` tabs after the one being edited (before, for a negative step), going round at the ends.
    func neighbor(by step: Int) -> String {
        guard let index = order.firstIndex(of: active) else { return active }
        let count = order.count
        return order[((index + step) % count + count) % count]
    }

    /// Closes a file whatever it holds: the reader chose to lose the changes.
    func discard(_ path: String) {
        let path = Self.normalized(path)
        guard path != main, let index = order.firstIndex(of: path) else { return }
        remove(path, at: index)
    }

    private func remove(_ path: String, at index: Int) {
        order.remove(at: index)
        buffers[path]?.onTextChange = nil
        buffers[path] = nil
        if primary == path { primary = order[max(0, index - 1)] }
        if secondary == path || secondary == primary {
            secondary = nil
            focusesSecondary = false
        }
    }

    private static func normalized(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }.joined(separator: "/")
    }
}
