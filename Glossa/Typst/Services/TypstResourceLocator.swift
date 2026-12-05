//
//  TypstResourceLocator.swift
//  Glossa
//
//  "Locate…" for a file the document reads and cannot find. The diagnostic says where in the source the missing path is
//  written; the reader picks the file that should be there. If it is inside the project the path is corrected to reach
//  it; if it is anywhere else (Typst cannot read outside the project) it is copied into `assets` first and the path points
//  at the copy. The path keeps its style: one that started with `/` stays from the root, any other stays relative to the
//  file that writes it. Plain file work, no UI: the panel and the messages live in `TypstContent+Locate`.
//

import Foundation

enum TypstResourceLocator {
    /// The path in `source` (the text of `file`) that a diagnostic over `range` (UTF-16 units) is about: the first one its range
    /// touches. `searchedAt` is the full path Typst says it looked at; a path that does not lead there from `root` means the text has
    /// changed since the compilation, and nothing is returned rather than the wrong string.
    static func reference(over range: Range<Int>, in source: String, file: String, searchedAt: String?, root: URL) -> TypstReferenceRewriter.Reference? {
        TypstReferenceRewriter.references(in: source).first { reference in
            let start = reference.range.location, end = start + reference.range.length
            // The diagnostic covers the string (quotes included) or the call around it.
            guard range.lowerBound <= end, range.upperBound >= start else { return false }
            guard let searchedAt else { return true }
            guard let resolved = TypstReferenceRewriter.resolve(reference.text, from: file) else { return false }
            let expected = root.appendingPathComponent(resolved)
            return TypstAssetImporter.canonicalComponents(of: URL(fileURLWithPath: searchedAt)) == TypstAssetImporter.canonicalComponents(of: expected)
        }
    }

    struct Fix: Equatable {
        /// What now goes between the quotes.
        let text: String
        /// The file was copied into the project to make it reachable.
        let copied: Bool
        /// Where it is in the project, from the root.
        let projectPath: String
    }

    /// The path to write in the file at `file` (from the root of `root`) to reach `picked`, bringing it into the project when it is outside.
    /// `original` is the path as written now.
    static func fix(picked: URL, root: URL, file: String, original: String, fileManager: FileManager = .default) throws -> Fix {
        var copied = false
        let projectPath: String
        if TypstAssetImporter.isInside(picked, folder: root) {
            projectPath = TypstAssetImporter.relativePath(of: picked, from: root)
        } else {
            let imported = try TypstAssetImporter.importFile(picked, documentDirectory: root, fileManager: fileManager)
            projectPath = imported.relativePath
            copied = imported.copied
        }
        let text = original.hasPrefix("/") ? "/" + projectPath : TypstReferenceRewriter.relativePath(to: projectPath, from: file)
        return Fix(text: text, copied: copied, projectPath: projectPath)
    }

    /// `path` as it goes inside a string literal.
    static func escaped(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
