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
    /// For a snippet of the catalog (`TypstSnippets`), its id: accepting it goes through the snippet insertion.
    var snippetID: String?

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

    /// What accepting `item` at `caret` writes: the typed text from `from` is replaced. In a snippet, `${name}` is
    /// written as `name` and each placeholder's range is given relative to the start of the text.
    static func insertion(accepting item: TypstCompletionItem, from: Int, caret: Int) -> (range: NSRange, text: String, placeholders: [NSRange]) {
        let expanded = expandAll(item.insertion)
        let start = max(0, min(from, caret))
        return (NSRange(location: start, length: caret - start), expanded.text, expanded.placeholders)
    }

    /// The same as one edit with the first placeholder selected (the end when there is none).
    static func edit(accepting item: TypstCompletionItem, from: Int, caret: Int) -> TypstAutoEdit.Edit {
        let found = insertion(accepting: item, from: from, caret: caret)
        let first = found.placeholders.first ?? NSRange(location: (found.text as NSString).length, length: 0)
        return TypstAutoEdit.Edit(range: found.range, text: found.text,
                                  selection: NSRange(location: found.range.location + first.location, length: first.length))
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
    /// digit or `_`/`-` of a name, or one of the characters that begin something (`#`, `.`, `(`, `,`, `:`, `$`, and `/` and `"` for a path).
    static func isTrigger(_ text: NSString, caret: Int) -> Bool {
        guard caret > 0, caret <= text.length,
              let scalar = Unicode.Scalar(text.character(at: caret - 1)) else { return false }
        let c = Character(scalar)
        return c.isLetter || c.isNumber || "_-#.(,:$/\"".contains(c)
    }
}
