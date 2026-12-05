//
//  TypstProjectFonts.swift
//  Glossa
//
//  A project can bring its own fonts: font files (`.ttf`, `.otf`, `.ttc`, `.otc`) in a `fonts` folder at its root are
//  available to the document, so it looks the same on every machine. This finds that folder and says whether what is in
//  it has changed since an engine was made from it (the engine's set of fonts is fixed once built, so a changed folder
//  needs a new engine). Plain file work, no UI.
//

import Foundation

enum TypstProjectFonts {
    static let folderName = "fonts"
    /// The font files the core reads (see `EXTENSIONS` in `fonts.rs`).
    static let extensions: Set<String> = ["ttf", "otf", "ttc", "otc"]
    /// How deep the core looks, and how many files are looked at here before giving up on a huge folder.
    static let maximumDepth = 8
    static let maximumFiles = 5_000

    /// The project's `fonts` folder, when it has one: a real folder inside the project (a link to a folder elsewhere is not followed,
    /// as the core does not follow them either).
    static func folder(in root: URL, fileManager: FileManager = .default) -> URL? {
        let candidate = root.appendingPathComponent(folderName, isDirectory: true)
        guard let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        return candidate
    }

    /// What is in `folder`: each font file's path, size and date, in order. Equal text means the same fonts.
    static func signature(of folder: URL, fileManager: FileManager = .default) -> String {
        var lines: [String] = []
        func scan(_ directory: URL, _ prefix: String, _ depth: Int) {
            guard depth <= maximumDepth, lines.count < maximumFiles,
                  let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
            for name in names.sorted() where !name.hasPrefix(".") {
                let url = directory.appendingPathComponent(name)
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]) else { continue }
                if values.isDirectory == true {
                    if values.isSymbolicLink != true { scan(url, prefix + name + "/", depth + 1) }
                } else if extensions.contains(url.pathExtension.lowercased()) {
                    let date = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                    lines.append("\(prefix)\(name)|\(values.fileSize ?? 0)|\(date)")
                }
                if lines.count >= maximumFiles { return }
            }
        }
        scan(folder, "", 0)
        return lines.joined(separator: "\n")
    }

    /// Whether a change to `path` (from the project's root) is inside the fonts folder, or the folder itself.
    static func isFontsPath(_ path: String) -> Bool {
        path == folderName || path.hasPrefix(folderName + "/")
    }
}
