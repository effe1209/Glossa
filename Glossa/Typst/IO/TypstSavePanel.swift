//
//  TypstSavePanel.swift
//  Glossa
//
//  The Save-As panel for a Typst source. It is the Markdown one with Typst's types, so the panel looks
//  and behaves the same and the name rule (add `.typ` unless the name already ends in it) lives in
//  one place.
//

import AppKit
import UniformTypeIdentifiers

@MainActor
enum TypstSavePanel {
    /// What a Typst source may be saved as, from the one list the open gate uses.
    static var allowedContentTypes: [UTType] {
        URL.glossaTypstExtensions.compactMap { UTType(filenameExtension: $0) }
    }

    /// `name` with `.typ` appended unless it already ends in it.
    static func fileName(for name: String) -> String {
        MarkdownSavePanel.fileName(for: name, allowedTypes: allowedContentTypes)
    }

    /// Runs the panel and returns the chosen destination, or nil if the user cancelled.
    static func runModal(defaultName: String) -> URL? {
        MarkdownSavePanel.runModal(defaultName: defaultName, allowedTypes: allowedContentTypes)
    }
}
