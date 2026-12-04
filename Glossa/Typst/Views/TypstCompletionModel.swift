//
//  TypstCompletionModel.swift
//  Glossa
//
//  What the completion popup shows and does, as plain values: the options a provider answered, which one is
//  chosen, which rows are in view, what accepting one writes, and when typing asks for completions. The
//  provider answers in UTF-16 units of the text (the view's own), so nothing here knows about bytes.
//

import Foundation

/// One option, as the popup shows it.
struct TypstCompletionItem: Equatable {
    var kind: String
    var label: String
    /// What replaces the typed text, with snippet markers like `${name}`; the label when nil.
    var apply: String?
    var detail: String?
    /// For a symbol, the character it stands for.
    var symbol: String?

    var insertion: String { apply ?? label }
}

/// The options at a caret: they replace the text from `from` (UTF-16 units) up to the caret.
struct TypstCompletionResult: Equatable {
    var from: Int
    var items: [TypstCompletionItem]
}

/// Asks for the options at `caret` (UTF-16 units) of `text`. Nil is nothing to offer. Cancelling the
/// task that awaits it is how a newer keystroke makes an older request moot.
typealias TypstCompletionProvider = @MainActor (_ text: String, _ caret: Int, _ explicit: Bool) async -> TypstCompletionResult?

/// The choice in a list of options, and the rows of it that are in view.
struct TypstCompletionModel: Equatable {
    static let visibleRows = 8

    private(set) var items: [TypstCompletionItem]
    private(set) var selected = 0
    private(set) var firstVisible = 0
    let from: Int

    init?(_ result: TypstCompletionResult, keeping label: String? = nil) {
        guard !result.items.isEmpty else { return nil }
        items = result.items
        from = result.from
        if let label, let index = items.firstIndex(where: { $0.label == label }) { select(index) }
    }

    var selectedItem: TypstCompletionItem { items[selected] }
    var visibleRange: Range<Int> { firstVisible..<min(items.count, firstVisible + Self.visibleRows) }

    /// Moves the choice by `delta` rows, wrapping around the ends.
    mutating func move(by delta: Int) {
        select(((selected + delta) % items.count + items.count) % items.count)
    }

    private mutating func select(_ index: Int) {
        selected = index
        if index < firstVisible { firstVisible = index }
        if index >= firstVisible + Self.visibleRows { firstVisible = index - Self.visibleRows + 1 }
    }

    mutating func choose(_ index: Int) {
        guard items.indices.contains(index) else { return }
        select(index)
    }

    // MARK: Accepting

    /// The edit that accepts `item` at `caret`: the typed text from `from` is replaced, as one undo step. In a
    /// snippet, `${name}` is written as `name` and selected so typing replaces it; `${}` leaves the caret there.
    static func edit(accepting item: TypstCompletionItem, from: Int, caret: Int) -> TypstAutoEdit.Edit {
        let (text, selection) = expand(item.insertion)
        let start = max(0, min(from, caret))
        return TypstAutoEdit.Edit(range: NSRange(location: start, length: caret - start), text: text,
                                  selection: NSRange(location: start + selection.location, length: selection.length))
    }

    /// Writes a snippet out: the text, and the range of its first placeholder (the end when it has none).
    static func expand(_ snippet: String) -> (text: String, selection: NSRange) {
        let all = expandAll(snippet)
        return (all.text, all.placeholders.first ?? NSRange(location: (all.text as NSString).length, length: 0))
    }

    /// Writes a snippet out with every placeholder: `${name}` becomes `name` (`${}` becomes nothing) and its range
    /// in the text is kept, in order. A marker that never closes stays as written.
    static func expandAll(_ snippet: String) -> (text: String, placeholders: [NSRange]) {
        var out = ""
        var placeholders: [NSRange] = []
        var rest = snippet[...]
        while let open = rest.range(of: "${") {
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].firstIndex(of: "}") else {
                out += rest[open.lowerBound...]
                rest = ""
                break
            }
            let name = String(rest[open.upperBound..<close])
            placeholders.append(NSRange(location: (out as NSString).length, length: (name as NSString).length))
            out += name
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        return (out, placeholders)
    }

    // MARK: When typing asks

    /// Whether the character before the caret is one after which options are worth asking for: a letter,
    /// digit or `_`/`-` of a name, or one of the characters that begin something (`#`, `.`, `(`, `,`, `:`, `$`).
    static func isTrigger(_ text: NSString, caret: Int) -> Bool {
        guard caret > 0, caret <= text.length,
              let scalar = Unicode.Scalar(text.character(at: caret - 1)) else { return false }
        let c = Character(scalar)
        return c.isLetter || c.isNumber || "_-#.(,:$".contains(c)
    }
}
