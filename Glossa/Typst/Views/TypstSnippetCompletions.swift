//
//  TypstSnippetCompletions.swift
//  Glossa
//
//  The snippets of the catalog as completion options, as pure rules. They are offered only where a snippet
//  makes sense and nobody is writing a sentence: on a word that begins a line (a `tab` in the middle of a
//  paragraph is just a word), and, while typing, only when the word is exactly a snippet's trigger (`tab`, `fig`,
//  `h1`), so ordinary prose never opens a popup. Asking with a key (⌥Esc) also offers every snippet whose trigger
//  begins with the word. They come before the core's options, in the one list.
//

import Foundation

enum TypstSnippetCompletions {
    /// What a snippet looks like in the popup list.
    static func item(for snippet: TypstSnippet) -> TypstCompletionItem {
        TypstCompletionItem(kind: "snippet", label: snippet.title, apply: nil, detail: "\(snippet.detail) Trigger: \(snippet.trigger).",
                            symbol: nil, snippetID: snippet.id)
    }

    /// The word before `caret` (letters and digits), when it begins its line (after any indentation) and the caret is not
    /// inside a longer word: where it starts, and what it is.
    static func word(in text: NSString, caret: Int) -> (start: Int, text: String)? {
        guard caret > 0, caret <= text.length else { return nil }
        func isWordCharacter(_ unit: unichar) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return false }
            return Character(scalar).isLetter || Character(scalar).isNumber
        }
        // A caret inside a word does not complete it.
        if caret < text.length, isWordCharacter(text.character(at: caret)) { return nil }
        var start = caret
        while start > 0, isWordCharacter(text.character(at: start - 1)) { start -= 1 }
        guard start < caret else { return nil }
        let line = text.lineRange(for: NSRange(location: start, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: start - line.location))
        guard before.allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }
        return (start, text.substring(with: NSRange(location: start, length: caret - start)))
    }

    /// The snippets offered at `caret`, with the offset their text replaces from; nil when none is.
    static func items(in text: NSString, caret: Int, explicit: Bool) -> (from: Int, items: [TypstCompletionItem])? {
        guard let found = word(in: text, caret: caret) else { return nil }
        let snippets: [TypstSnippet]
        if explicit {
            snippets = TypstSnippets.matching(found.text)
        } else {
            snippets = TypstSnippets.snippet(forTrigger: found.text).map { [$0] } ?? []
        }
        guard !snippets.isEmpty else { return nil }
        return (found.start, snippets.map(item(for:)))
    }

    /// The core's answer with the snippets in front. The core's options are kept only when they replace the same text
    /// (they begin where the snippets' word does); otherwise the snippets stand alone.
    static func merged(core: TypstCompletionResult?, text: String, caret: Int, explicit: Bool) -> TypstCompletionResult? {
        guard let snippets = items(in: text as NSString, caret: caret, explicit: explicit) else { return core }
        let shared = core.flatMap { $0.from == snippets.from ? $0.items : nil } ?? []
        return TypstCompletionResult(from: snippets.from, items: snippets.items + shared)
    }
}
