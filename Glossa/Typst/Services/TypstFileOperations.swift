//
//  TypstFileOperations.swift
//  Glossa
//
//  What the file explorer can do to the files of a project: make a new Typst file or folder, rename, move, duplicate,
//  copy files in (from the project or from anywhere the pasteboard names), and move to the Trash. Every place is a path
//  from the project's root and every result is one too, so the caller can update what it shows. Nothing leaves the
//  folder: a name with a slash, a hidden name (the explorer does not show those) and a path that climbs out are refused,
//  and nothing is ever overwritten: a name that is taken is refused, a copy takes a free one ("a copy.typ").
//
//  The system calls are handed in (`Seams`) so the rules run on a temporary folder in tests and the Trash is never
//  touched there.
//

import Foundation

struct TypstFileOperations {
    enum Failure: Error, Equatable {
        /// The name is empty or cannot be one (a slash, a colon, a dot at the start, too long).
        case invalidName
        /// Something with that name is there already.
        case exists
        /// The place is not inside the project, or is hidden.
        case outsideProject
        /// What the operation is about is not there.
        case missing
        /// The system refused (permissions, a full disk).
        case failed(String)
    }

    struct Seams {
        var trash: (URL) throws -> Void
        static let system = Seams(trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
    }

    let root: URL
    private let fileManager: FileManager
    private let seams: Seams

    init(root: URL, fileManager: FileManager = .default, seams: Seams = .system) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        self.fileManager = fileManager
        self.seams = seams
    }

    // MARK: Names and places

    static let maximumNameLength = 255

    /// Whether `name` can be the name of one file or folder.
    static func isValid(name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.utf8.count <= maximumNameLength && !trimmed.hasPrefix(".")
            && !trimmed.contains("/") && !trimmed.contains(":") && !trimmed.contains("\0")
    }

    /// A new Typst file's name: `.typ` is added when the name has no extension of its own.
    static func typstFileName(from name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return (trimmed as NSString).pathExtension.isEmpty ? trimmed + ".typ" : trimmed
    }

    func url(for path: String) -> URL { path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) } }

    /// `path` cleaned up (no empty parts or dots), nil when it climbs out, is hidden or is absolute.
    private func normalized(_ path: String) -> String? {
        guard !path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }
        guard !parts.contains(where: { $0 == ".." || $0.hasPrefix(".") }) else { return nil }
        return parts.joined(separator: "/")
    }

    /// A folder of the project ("" is the root) that exists, as a normalized path.
    private func existingFolder(_ path: String) -> Result<String, Failure> {
        guard let clean = normalized(path) else { return .failure(.outsideProject) }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url(for: clean).path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(.missing)
        }
        return .success(clean)
    }

    private func exists(_ url: URL) -> Bool { (try? url.checkResourceIsReachable()) == true || fileManager.fileExists(atPath: url.path) || isLink(url) }

    private func isLink(_ url: URL) -> Bool { (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil }

    private static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    // MARK: Making

    enum Kind { case file, folder }

    /// Makes an empty Typst file (or a folder) called `name` in `folder`; returns its path.
    func create(_ kind: Kind, named name: String, in folder: String) -> Result<String, Failure> {
        guard Self.isValid(name: name) else { return .failure(.invalidName) }
        let parent: String
        switch existingFolder(folder) {
        case .failure(let failure): return .failure(failure)
        case .success(let path): parent = path
        }
        let finalName = kind == .file ? Self.typstFileName(from: name) : name.trimmingCharacters(in: .whitespaces)
        let path = Self.join(parent, finalName)
        let target = url(for: path)
        guard !exists(target) else { return .failure(.exists) }
        do {
            switch kind {
            case .file: try Data().write(to: target, options: .withoutOverwriting)
            case .folder: try fileManager.createDirectory(at: target, withIntermediateDirectories: false)
            }
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
        return .success(path)
    }

    // MARK: Renaming

    /// Gives the file or folder at `path` the name `name`, in the same folder; returns the new path.
    func rename(_ path: String, to name: String) -> Result<String, Failure> {
        guard Self.isValid(name: name) else { return .failure(.invalidName) }
        guard let clean = normalized(path), !clean.isEmpty else { return .failure(.outsideProject) }
        let source = url(for: clean)
        guard exists(source) else { return .failure(.missing) }
        let parent = (clean as NSString).deletingLastPathComponent
        let newName = name.trimmingCharacters(in: .whitespaces)
        let newPath = Self.join(parent, newName)
        let target = url(for: newPath)
        // Only the case of the name may change on a disk that does not tell `A` from `a`.
        let sameNameDifferentCase = newName.lowercased() == (clean as NSString).lastPathComponent.lowercased()
        guard newPath != clean else { return .success(clean) }
        guard sameNameDifferentCase || !exists(target) else { return .failure(.exists) }
        do { try fileManager.moveItem(at: source, to: target) } catch { return .failure(.failed(error.localizedDescription)) }
        return .success(newPath)
    }

    // MARK: Moving

    /// Moves the file or folder at `path` into `folder` ("" is the root), keeping its name; returns the new path. Into the
    /// folder it is already in is no change. Nothing is overwritten, and a folder cannot go into itself or what it holds.
    func move(_ path: String, into folder: String) -> Result<String, Failure> {
        guard let clean = normalized(path), !clean.isEmpty else { return .failure(.outsideProject) }
        let source = url(for: clean)
        guard exists(source) else { return .failure(.missing) }
        let target: String
        switch existingFolder(folder) {
        case .failure(let failure): return .failure(failure)
        case .success(let path): target = path
        }
        if target == clean || target.hasPrefix(clean + "/") { return .failure(.failed("A folder cannot be moved into itself.")) }
        let newPath = Self.join(target, (clean as NSString).lastPathComponent)
        guard newPath != clean else { return .success(clean) }
        guard !exists(url(for: newPath)) else { return .failure(.exists) }
        do { try fileManager.moveItem(at: source, to: url(for: newPath)) } catch { return .failure(.failed(error.localizedDescription)) }
        return .success(newPath)
    }

    // MARK: Copying

    /// The free name beside `name` for a copy: "a copy.typ", then "a copy 2.typ", and so on.
    func freeCopyName(for name: String, in folder: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        func candidate(_ n: Int) -> String {
            let stem = n == 1 ? "\(base) copy" : "\(base) copy \(n)"
            return ext.isEmpty ? stem : stem + "." + ext
        }
        var n = 1
        while exists(url(for: Self.join(folder, candidate(n)))) { n += 1 }
        return candidate(n)
    }

    /// A copy of the file or folder at `path` beside it; returns the copy's path.
    func duplicate(_ path: String) -> Result<String, Failure> {
        guard let clean = normalized(path), !clean.isEmpty else { return .failure(.outsideProject) }
        let source = url(for: clean)
        guard exists(source) else { return .failure(.missing) }
        let parent = (clean as NSString).deletingLastPathComponent
        let newPath = Self.join(parent, freeCopyName(for: (clean as NSString).lastPathComponent, in: parent))
        do { try fileManager.copyItem(at: source, to: url(for: newPath)) } catch { return .failure(.failed(error.localizedDescription)) }
        return .success(newPath)
    }

    /// Copies the files at `sources` (anywhere) into `folder`; a name that is taken gets the free copy name. Returns the paths
    /// made, and the failures with the file each was about. A folder cannot be copied into itself.
    func copy(_ sources: [URL], into folder: String) -> (made: [String], failures: [(URL, Failure)]) {
        let target: String
        switch existingFolder(folder) {
        case .failure(let failure): return ([], sources.map { ($0, failure) })
        case .success(let path): target = path
        }
        var made: [String] = [], failures: [(URL, Failure)] = []
        let destinationComponents = url(for: target).pathComponents
        for source in sources {
            let name = source.lastPathComponent
            guard Self.isValid(name: name) else { failures.append((source, .invalidName)); continue }
            guard exists(source) else { failures.append((source, .missing)); continue }
            let resolved = source.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            if destinationComponents.count >= resolved.count, Array(destinationComponents.prefix(resolved.count)) == resolved {
                failures.append((source, .failed("A folder cannot be copied into itself."))); continue
            }
            let finalName = exists(url(for: Self.join(target, name))) ? freeCopyName(for: name, in: target) : name
            let path = Self.join(target, finalName)
            do { try fileManager.copyItem(at: source, to: url(for: path)); made.append(path) } catch {
                failures.append((source, .failed(error.localizedDescription)))
            }
        }
        return (made, failures)
    }

    // MARK: Removing

    /// Moves the file or folder to the Trash.
    func trash(_ path: String) -> Result<Void, Failure> {
        guard let clean = normalized(path), !clean.isEmpty else { return .failure(.outsideProject) }
        let target = url(for: clean)
        guard exists(target) else { return .failure(.missing) }
        do { try seams.trash(target) } catch { return .failure(.failed(error.localizedDescription)) }
        return .success(())
    }
}
