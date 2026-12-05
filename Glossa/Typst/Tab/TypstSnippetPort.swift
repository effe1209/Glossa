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

    /// The editor that filled the port last: with two columns, the one the reader works in.
    @ObservationIgnored private weak var owner: AnyObject?

    /// `owner` becomes the editor the menus insert into.
    func claim(by owner: AnyObject, insert: @escaping (TypstSnippet) -> Void) {
        self.owner = owner
        self.insert = insert
    }

    func isClaimed(by owner: AnyObject) -> Bool { self.owner === owner && isAvailable }

    /// Empties the port, unless another editor has taken it since.
    func release(by owner: AnyObject) {
        guard self.owner === owner else { return }
        self.owner = nil
        insert = nil
    }

    /// Returns whether an editor took it.
    @discardableResult
    func send(_ snippet: TypstSnippet) -> Bool {
        guard let insert else { return false }
        insert(snippet)
        return true
    }
}
