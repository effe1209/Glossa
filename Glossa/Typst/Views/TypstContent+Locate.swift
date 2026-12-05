//
//  TypstContent+Locate.swift
//  Glossa
//
//  The Locate… button of the problems bar for a file the document reads and cannot find. The reader picks the file; the
//  path in the source is corrected to reach it (see `TypstResourceLocator`), as one step that Undo takes back. A file from
//  outside the project is copied into `assets` first.
//

import AppKit

extension TypstContent {
    /// Asks for the file `item` is missing and fixes the path in the source. Returns what to tell the reader (nil when they
    /// backed out).
    func locateMissingFile(for item: TypstDiagnosticItem) -> String? {
        guard case .missingFile(let searchedAt) = item.kind, let range = item.utf16Range else { return nil }
        let path = item.file ?? projectFiles?.active ?? buffer.url?.lastPathComponent ?? ""
        let root: URL
        let target: TypstBuffer
        if let files = projectFiles {
            guard let opened = files.buffer(for: path) else { return "Open “\(path)” first." }
            root = files.root
            target = opened
        } else {
            guard let url = buffer.url else { return "Save the document first: files are looked for next to it." }
            root = url.deletingLastPathComponent()
            target = buffer
        }
        let text = target.text
        guard let reference = TypstResourceLocator.reference(over: range, in: text, file: path, searchedAt: searchedAt, root: root) else {
            return "The path could not be found in the source. Compile again, then try once more."
        }
        guard let picked = Self.pickMissingFile(named: reference.text, startingAt: root) else { return nil }

        let fix: TypstResourceLocator.Fix
        do {
            fix = try TypstResourceLocator.fix(picked: picked, root: root, file: path, original: reference.text)
        } catch let error as TypstAssetImporter.ImportError {
            if case .notWritable = error, projectFiles == nil,
               let granted = allowFolder(root, ask: { Self.pickFolder(startingAt: $0, purpose: "copy files into an assets folder next to this document") }),
               TypstImageInsertion.covers(granted, root),
               let retry = try? TypstResourceLocator.fix(picked: picked, root: root, file: path, original: reference.text) {
                fix = retry
            } else {
                return error.message
            }
        } catch {
            return "The file could not be copied: \(error.localizedDescription)"
        }

        let edited = (text as NSString).replacingCharacters(in: reference.range, with: TypstResourceLocator.escaped(fix.text))
        target.replaceTextUndoably(edited, actionName: "Locate File")
        return fix.copied ? "Copied “\(picked.lastPathComponent)” into the project as “\(fix.projectPath)”." : nil
    }

    private static func pickMissingFile(named name: String, startingAt folder: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Locate File"
        panel.message = "Choose the file “\(name)” should lead to. A file from outside the project is copied into its assets folder."
        panel.prompt = "Locate"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        return panel.runModal() == .OK ? panel.url : nil
    }
}
