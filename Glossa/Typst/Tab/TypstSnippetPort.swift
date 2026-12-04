//
//  TypstSnippetPort.swift
//  Glossa
//
//  The way a menu or a bar reaches the source editor of a Typst tab to insert a snippet. The editor, when
//  it is on screen, sets `insert`; when it is gone (the preview alone is shown, the tab closed) the port is
//  empty and nothing can be inserted. The content owns the port, the editor fills it.
//

import Foundation
import Observation

/// Observable, so a menu that asks `isAvailable` follows the editor coming and going.
@MainActor
@Observable
final class TypstSnippetPort {
    /// Inserts a snippet at the selection of the editor; nil while no editor is on screen.
    @ObservationIgnored private var inserter: ((TypstSnippet) -> Void)?
    /// Whether an editor is on screen: what menus watch.
    private(set) var isAvailable = false

    var insert: ((TypstSnippet) -> Void)? {
        get { inserter }
        set {
            inserter = newValue
            isAvailable = newValue != nil
        }
    }

    /// Returns whether an editor took it.
    @discardableResult
    func send(_ snippet: TypstSnippet) -> Bool {
        guard let insert else { return false }
        insert(snippet)
        return true
    }
}
