//
//  TypstReferenceRewriter.swift
//  Glossa
//
//  When a file of a project is renamed or moved, the paths other files write to reach it (and the paths it writes to
//  reach others) stop being right. This finds those paths in the source of a file and says what they become, without
//  touching anything: the caller shows the list, then applies it.
//
//  What counts as a path: the string that follows `include` or `import`, or the first one in the parentheses of
//  `image(`, `read(`, `csv(`, `json(`, `yaml(`, `toml(`, `xml(`, `cbor(`, `bibliography(` and `pdf.embed(`. Comments and
//  raw text are skipped. A path is read as Typst reads it: from the folder of the file that writes it, or from the root
//  of the project when it starts with `/`; one that names a package (`@preview/...`), a web address or something outside
//  the project is left alone, and so is one that leads to nothing (it was already wrong, and rewriting it would only
//  move the mistake). A path keeps its style: root-relative stays root-relative, relative stays relative.
//
//  Limits: a path held in a variable, built from pieces, or listed inside an array (`bibliography(("a.bib", "b.bib"))`)
//  is not seen; and prose that happens to read `image("x.png")` outside code would be taken for a path.
//

import Foundation

enum TypstReferenceRewriter {
    /// A path in a source: where its text (between the quotes) lies, in UTF-16 units, and the zero-based line.
    struct Reference: Equatable {
        let range: NSRange
        let text: String
        let line: Int
    }

    /// What one reference becomes.
    struct Change: Equatable {
        let line: Int
        let range: NSRange
        let old: String
        let new: String
    }

    struct Outcome: Equatable {
        let text: String
        let changes: [Change]
    }

    private static let functions: Set<String> = ["image", "read", "csv", "json", "yaml", "toml", "xml", "cbor", "bibliography", "embed"]
    private static let keywords: Set<String> = ["include", "import"]

    private static func ascii(_ character: Unicode.Scalar) -> UInt16 { UInt16(character.value) }

    // MARK: Finding

    /// The paths written in `source`, in order.
    static func references(in source: String) -> [Reference] {
        let units = Array(source.utf16)
        let count = units.count
        var found: [Reference] = []
        var line = 0
        var i = 0
        func unit(_ index: Int) -> UInt16? { index >= 0 && index < count ? units[index] : nil }
        let slash = ascii("/"), star = ascii("*"), newline = ascii("\n")
        let quote = ascii("\""), backslash = ascii("\\"), tick = ascii("`")
        while i < count {
            let c = units[i]
            if c == newline { line += 1; i += 1; continue }
            if c == backslash { i += 2; continue }
            if c == slash, unit(i + 1) == slash {
                while i < count, units[i] != newline { i += 1 }
                continue
            }
            if c == slash, unit(i + 1) == star {
                var depth = 1
                i += 2
                while i < count, depth > 0 {
                    if units[i] == slash, unit(i + 1) == star { depth += 1; i += 2 }
                    else if units[i] == star, unit(i + 1) == slash { depth -= 1; i += 2 }
                    else { if units[i] == newline { line += 1 }; i += 1 }
                }
                continue
            }
            if c == tick {
                var run = 0
                while unit(i + run) == tick { run += 1 }
                i += run
                if run == 2 { continue }
                // Raw text ends at the next run of as many backticks.
                while i < count {
                    if units[i] == tick {
                        var closing = 0
                        while unit(i + closing) == tick { closing += 1 }
                        i += closing
                        if closing == run { break }
                    } else {
                        if units[i] == newline { line += 1 }
                        i += 1
                    }
                }
                continue
            }
            if c == quote {
                let start = i + 1
                var j = start
                var newlines = 0
                while j < count, units[j] != quote {
                    if units[j] == backslash { j += 2; continue }
                    if units[j] == newline { newlines += 1 }
                    j += 1
                }
                guard j < count else { break }
                if introducesPath(before: i, in: units) {
                    let range = NSRange(location: start, length: j - start)
                    found.append(Reference(range: range, text: String(utf16CodeUnits: Array(units[start..<j]), count: j - start), line: line))
                }
                line += newlines
                i = j + 1
                continue
            }
            i += 1
        }
        return found
    }

    /// Whether the string that opens at `quote` follows `include`/`import` or the opening parenthesis of a function that reads a file.
    private static func introducesPath(before quote: Int, in units: [UInt16]) -> Bool {
        var k = quote - 1
        func skipBlanks() { while k >= 0, isBlank(units[k]) { k -= 1 } }
        skipBlanks()
        guard k >= 0 else { return false }
        let viaParenthesis = units[k] == ascii("(")
        if viaParenthesis { k -= 1; skipBlanks() }
        let end = k
        while k >= 0, isIdentifier(units[k]) { k -= 1 }
        guard end > k else { return false }
        let word = String(utf16CodeUnits: Array(units[(k + 1)...end]), count: end - k)
        // A name after a dot is a method (`x.image(`), except `pdf.embed(`.
        if k >= 0, units[k] == ascii(".") {
            guard viaParenthesis, word == "embed", k >= 3 else { return false }
            return String(utf16CodeUnits: Array(units[(k - 3)..<k]), count: 3) == "pdf"
        }
        return viaParenthesis ? functions.contains(word) : keywords.contains(word)
    }

    private static func isBlank(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

    private static func isIdentifier(_ c: UInt16) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x2D
    }

    // MARK: Paths

    /// The folders of a path, "." and ".." resolved; nil when it climbs out of the root.
    private static func components(_ path: String) -> [String]? {
        var result: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { guard !result.isEmpty else { return nil }; result.removeLast(); continue }
            result.append(String(part))
        }
        return result
    }

    /// The project path `reference` names when written in `file` (a path from the root), nil for a package, an address,
    /// something that climbs out of the project, or nothing.
    static func resolve(_ reference: String, from file: String) -> String? {
        guard !reference.isEmpty, !reference.hasPrefix("@"), !reference.contains("://"), !reference.contains("\\") else { return nil }
        let base: [String] = reference.hasPrefix("/") ? [] : Array((components(file) ?? []).dropLast())
        guard let parts = components((base + [reference.hasPrefix("/") ? String(reference.dropFirst()) : reference]).joined(separator: "/")),
              !parts.isEmpty else { return nil }
        return parts.joined(separator: "/")
    }

    /// How `file` writes a path to `target` (both from the root), relative to the folder of `file`.
    static func relativePath(to target: String, from file: String) -> String {
        let from = Array((components(file) ?? []).dropLast())
        let to = components(target) ?? []
        // The last part is the file's own name: it never counts as a shared folder.
        var common = 0
        while common < from.count, common < to.count - 1, from[common] == to[common] { common += 1 }
        let up = Array(repeating: "..", count: from.count - common)
        return (up + to[common...]).joined(separator: "/")
    }

    // MARK: Rewriting

    /// `source`, the text of the file at `path`, with its paths brought up to date for a project in which the file is now at
    /// `newPath` and every other path `mapping` knows has moved. `exists` says whether a path (as it is now) names a file or folder.
    static func rewrite(_ source: String, at path: String, movedTo newPath: String,
                        mapping: (String) -> String?, exists: (String) -> Bool) -> Outcome {
        var changes: [Change] = []
        for reference in references(in: source) {
            guard let target = resolve(reference.text, from: path), exists(target) else { continue }
            let newTarget = mapping(target) ?? target
            guard newTarget != target || newPath != path else { continue }
            let written = reference.text.hasPrefix("/") ? "/" + newTarget : relativePath(to: newTarget, from: newPath)
            guard written != reference.text else { continue }
            changes.append(Change(line: reference.line, range: reference.range, old: reference.text, new: written))
        }
        guard !changes.isEmpty else { return Outcome(text: source, changes: []) }
        var text = source as NSString
        for change in changes.reversed() {
            text = text.replacingCharacters(in: change.range, with: escaped(change.new)) as NSString
        }
        return Outcome(text: text as String, changes: changes)
    }

    private static func escaped(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
