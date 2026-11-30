//
//  NewDocumentKind.swift
//  Glossa
//
//  The kinds of blank document Glossa can start, in the order they are offered: the start screen's buttons,
//  the split chooser's and File ▸ New take their titles, icons and creation from here, so a new kind is
//  added in one place and every entry point creates it the same way.
//

import Foundation

/// What can create a blank document of each kind. `TabManager` is the one conformer.
@MainActor
protocol NewDocumentCreating: AnyObject {
    func newMarkdownDocument()
    func newTypstDocument()
}

enum NewDocumentKind: CaseIterable, Equatable {
    case markdown
    case typst

    /// The start screen's and the split chooser's button.
    var buttonTitle: String {
        switch self {
        case .markdown: "New Markdown"
        case .typst: "New Typst"
        }
    }

    /// The File ▸ New menu item.
    var menuTitle: String {
        switch self {
        case .markdown: "New Markdown Document"
        case .typst: "New Typst Document"
        }
    }

    var systemImage: String {
        switch self {
        case .markdown: "square.and.pencil"
        case .typst: "t.square"
        }
    }

    /// Starts a blank document of this kind.
    @MainActor
    func create(in creator: some NewDocumentCreating) {
        switch self {
        case .markdown: creator.newMarkdownDocument()
        case .typst: creator.newTypstDocument()
        }
    }
}
