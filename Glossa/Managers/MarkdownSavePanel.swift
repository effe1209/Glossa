//
//  MarkdownSavePanel.swift
//  Glossa
//
//  The single builder for the Markdown Save-As `NSSavePanel`. Both ⌘⇧S
//  (`TabManager.saveMarkdownDocumentAs`) and the quit-time path
//  (`AppDelegate.runSyncSaveAs`) route here so the allowed content types and the
//  default file name never disagree (previously the two sites differed: one
//  checked all markdown extensions, the other only `.md`, offering a
//  `notes.markdown` tab inconsistently). Lives in the markdown layer so
//  AppDelegate never has to know the markdown UTTypes.
//

import AppKit
import UniformTypeIdentifiers

@MainActor
enum MarkdownSavePanel {
    /// Builds + runs the Markdown Save-As panel modally and returns the chosen
    /// destination URL, or `nil` if the user cancelled. `defaultName` is offered
    /// in the name field with a Markdown extension appended when it lacks one — so
    /// a `notes.markdown` default is preserved, while an extensionless `Untitled`
    /// becomes `Untitled.md`. Allowed types come from `URL.glossaMarkdownExtensions`,
    /// the single authority, so they can't drift from the open gate.
    ///
    /// `allowedTypes` is for a caller that saves something other than Markdown
    /// through the same panel: it replaces the allowed types, and the name gets the
    /// first of their extensions instead of `.md`. Left `nil`, nothing changes.
    static func runModal(defaultName: String, allowedTypes: [UTType]? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = allowedTypes ?? allowedContentTypes
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = allowedTypes.map { fileName(for: defaultName, allowedTypes: $0) }
            ?? markdownFileName(for: defaultName)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    /// What a Markdown file may be saved as, here and in EPUB's highlight export.
    static var allowedContentTypes: [UTType] {
        URL.glossaMarkdownExtensions.compactMap { UTType(filenameExtension: $0) }
    }

    /// Appends a `.md` extension to `name` unless it already ends in any of the
    /// Markdown family extensions — the one consistent rule both call sites share.
    static func markdownFileName(for name: String) -> String {
        let lower = name.lowercased()
        let hasMarkdownExt = URL.glossaMarkdownExtensions.contains { lower.hasSuffix(".\($0)") }
        return hasMarkdownExt ? name : "\(name).md"
    }

    /// Appends the first extension of `allowedTypes` to `name` unless it already ends
    /// in any of them. No types (any file may be saved) leaves the name as it is.
    static func fileName(for name: String, allowedTypes: [UTType]) -> String {
        let extensions = allowedTypes.flatMap { $0.tags[.filenameExtension] ?? [] }
        let lower = name.lowercased()
        guard let first = extensions.first,
              !extensions.contains(where: { lower.hasSuffix(".\($0.lowercased())") }) else { return name }
        return "\(name).\(first)"
    }
}
