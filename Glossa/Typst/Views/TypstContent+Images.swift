//
//  TypstContent+Images.swift
//  Glossa
//
//  Insert ▸ Image and Figure for a Typst tab: the real panels and alerts behind `TypstImageInsertion`. The reader
//  picks a picture; it is copied next to the document, and the snippet that points at the copy goes in at the
//  caret. When the sandbox does not let the app write next to the document, a second panel asks the reader to allow
//  the document's folder, and that access is held while the tab is open.
//

import AppKit
import UniformTypeIdentifiers

extension TypstContent {
    /// Picks a picture and inserts it (or a figure around it) at the caret of the source.
    func insertImage(_ kind: TypstImageInsertion.Kind) {
        let seams = TypstImageInsertion.Seams(
            pickImage: { Self.pickImage() },
            requestFolderAccess: { [weak self] folder in
                guard let granted = Self.pickFolder(startingAt: folder, purpose: "copy images into an assets folder next to this document") else { return nil }
                self?.documentFolderAccess = MarkdownFileAccess(url: granted, requestSecurityScope: true)
                return granted
            },
            tell: { title, message in Self.alert(title, message) }
        )
        if case .insert(let snippet) = TypstImageInsertion.run(kind, documentURL: buffer.url, seams: seams) {
            insertSnippet(snippet)
        }
    }

    private static func pickImage() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Insert Image"
        panel.message = "Choose an image to insert. It is copied next to the document, in an assets folder."
        panel.prompt = "Insert"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = TypstAssetImporter.imageExtensions.compactMap { UTType(filenameExtension: $0) }
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Asks the reader to allow the document's folder, so that the app can write `purpose` there.
    static func pickFolder(startingAt folder: URL, purpose: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Allow Access to the Document’s Folder"
        panel.message = "Glossa needs your permission to \(purpose). Choose the folder that contains it."
        panel.prompt = "Allow Access"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func alert(_ title: String, _ message: String) {
        // A modal in the test host would hold every test behind it.
        guard !TestEnvironment.isRunningTests else { return }
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
