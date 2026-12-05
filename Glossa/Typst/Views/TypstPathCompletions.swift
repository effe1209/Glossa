//
//  TypstPathCompletions.swift
//  Glossa
//
//  File names as completion options inside the quotes of `#include "…"`, `image("…")`, `bibliography("…")` and the
//  functions that read a file. The rules are pure: the folder listing is handed in. What is typed picks the folder: a
//  path starting with `/` begins at the project's root, any other at the folder of the file being edited (as Typst
//  reads it), `../` goes up; the rest is the start of a name. When it is exactly the name of a folder (`/Tabelle`), the
//  options are what is inside that folder. Folders come first and end with `/`, so choosing one goes on into it; files
//  are only those the function can use (an image takes pictures, `include` takes Typst files).
//

import Foundation

enum TypstPathCompletions {
    struct Entry: Equatable {
        var name: String
        var isFolder: Bool
    }

    enum Kind: Equatable {
        case typst, image, bibliography, data, any

        func accepts(_ name: String) -> Bool {
            let ext = (name as NSString).pathExtension.lowercased()
            switch self {
            case .any: return true
            case .typst: return ext == "typ"
            case .image: return ["png", "jpg", "jpeg", "gif", "svg", "webp", "bmp", "tif", "tiff"].contains(ext)
            case .bibliography: return ["bib", "yml", "yaml"].contains(ext)
            case .data: return ["csv", "json", "yaml", "yml", "toml", "xml", "cbor", "txt"].contains(ext)
            }
        }

        var label: String {
            switch self {
            case .typst: "Typst file"
            case .image: "Picture"
            case .bibliography: "Bibliography"
            case .data: "Data file"
            case .any: "File"
            }
        }
    }

    /// What was found at the caret.
    enum Outcome: Equatable {
        /// The caret is not in a path string: the other completions answer.
        case notAPath
        /// It is: these options, or none (nothing matches, so nothing else is offered either).
        case options(TypstCompletionResult?)
    }

    static let functions: [String: Kind] = [
        "include": .typst, "import": .typst, "image": .image, "bibliography": .bibliography, "read": .any,
        "csv": .data, "json": .data, "yaml": .data, "toml": .data, "xml": .data, "cbor": .data, "pdf": .any,
    ]

    /// The string the caret is in, when it is the path argument of one of `functions`: where its text starts (UTF-16
    /// units), what is typed of it, and what the function reads.
    static func context(in text: NSString, caret: Int) -> (from: Int, typed: String, kind: Kind)? {
        guard caret >= 0, caret <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: caret - line.location)) as NSString
        // The last quote that is still open on the line (a backslash escapes the next character).
        var open: Int?
        var index = 0
        while index < before.length {
            let unit = before.character(at: index)
            if unit == 0x5C { index += 2; continue }
            if unit == 0x22 { open = open == nil ? index : nil }
            index += 1
        }
        guard let open else { return nil }
        let head = before.substring(to: open)
        guard let match = head.range(of: #"(?:^|[^A-Za-z0-9_\-.])([A-Za-z]+)\s*\(?\s*$"#, options: .regularExpression) else { return nil }
        let name = head[match].trimmingCharacters(in: CharacterSet(charactersIn: "( \t"))
            .drop { !$0.isLetter }
        guard let kind = functions[String(name)] else { return nil }
        let typed = before.substring(from: open + 1)
        return (line.location + open + 1, typed, kind)
    }

    /// `base` followed by `relative`, with `.` and `..` resolved; nil when it climbs out of the project.
    static func resolve(_ base: String, _ relative: String) -> String? {
        var parts = base.split(separator: "/").map(String.init)
        for part in relative.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if part == "." { continue }
            if part == ".." { guard !parts.isEmpty else { return nil }; parts.removeLast() } else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }

    /// The options at `caret`. `directory` is the folder of the file being edited, from the project's root ("" for the
    /// root); `entries` lists a folder (from the root).
    static func outcome(text: String, caret: Int, directory: String, entries: (String) -> [Entry]) -> Outcome {
        guard let found = context(in: text as NSString, caret: caret) else { return .notAPath }
        let typed = found.typed
        let isRoot = typed.hasPrefix("/")
        let slash = (typed as NSString).range(of: "/", options: .backwards)
        let folderPart = slash.location == NSNotFound ? "" : (typed as NSString).substring(to: slash.location + 1)
        let prefix = slash.location == NSNotFound ? typed : (typed as NSString).substring(from: slash.location + 1)
        let folder = isRoot ? resolve("", folderPart) : resolve(directory, folderPart)
        guard let folder else { return .options(nil) }

        func options(in folder: String, shownAs shown: String, matching prefix: String) -> [TypstCompletionItem] {
            let wanted = entries(folder).filter { $0.isFolder || found.kind.accepts($0.name) }
            let lower = prefix.lowercased()
            var matches = wanted.filter { $0.name.lowercased().hasPrefix(lower) }
            if matches.isEmpty, !lower.isEmpty { matches = wanted.filter { $0.name.lowercased().contains(lower) } }
            return matches
                .sorted(by: order)
                .map { entry in
                    let text = shown + entry.name + (entry.isFolder ? "/" : "")
                    return TypstCompletionItem(kind: "path", label: text, apply: nil, detail: entry.isFolder ? "Folder" : found.kind.label)
                }
        }

        var items = options(in: folder, shownAs: folderPart, matching: prefix)
        // The name of a folder, typed in full, shows what the folder holds.
        if !prefix.isEmpty, let exact = entries(folder).first(where: { $0.isFolder && $0.name.lowercased() == prefix.lowercased() }) {
            let inside = options(in: folder.isEmpty ? exact.name : folder + "/" + exact.name, shownAs: folderPart + exact.name + "/", matching: "")
            if !inside.isEmpty { items = inside }
        }
        return .options(items.isEmpty ? nil : TypstCompletionResult(from: found.from, items: items))
    }

    /// Folders first, then by name as Finder sorts them.
    private static func order(_ a: Entry, _ b: Entry) -> Bool {
        if a.isFolder != b.isFolder { return a.isFolder }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}
