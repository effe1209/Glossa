//
//  TypstBracketMatch.swift
//  Glossa
//
//  Which bracket closes the one the caret (or the mouse) is on, as a pure rule: `(` `)`, `[` `]` and `{` `}`, each
//  kind counted on its own, a backslash-escaped one not counted. Offsets are UTF-16 units, as in `NSTextView`.
//

import Foundation

enum TypstBracketMatch {
    private static let openers: [unichar: unichar] = [0x28: 0x29, 0x5B: 0x5D, 0x7B: 0x7D]
    private static let closers: [unichar: unichar] = [0x29: 0x28, 0x5D: 0x5B, 0x7D: 0x7B]
    /// How far from the bracket the search goes, so that a huge text never stalls a keystroke.
    static let reach = 200_000

    /// The bracket at `index` and its partner, in text order; nil when it is not a bracket, is escaped, or has no partner.
    static func pair(in text: NSString, at index: Int) -> (NSRange, NSRange)? {
        guard index >= 0, index < text.length, !isEscaped(text, index) else { return nil }
        let unit = text.character(at: index)
        if let closer = openers[unit] {
            var depth = 0
            var i = index
            let limit = min(text.length, index + reach)
            while i < limit {
                let c = text.character(at: i)
                if c == 0x5C { i += 2; continue }
                if c == unit { depth += 1 } else if c == closer {
                    depth -= 1
                    if depth == 0 { return (NSRange(location: index, length: 1), NSRange(location: i, length: 1)) }
                }
                i += 1
            }
        } else if let opener = closers[unit] {
            var depth = 0
            var i = index
            let limit = max(0, index - reach)
            while i >= limit {
                let c = text.character(at: i)
                if !isEscaped(text, i) {
                    if c == unit { depth += 1 } else if c == opener {
                        depth -= 1
                        if depth == 0 { return (NSRange(location: i, length: 1), NSRange(location: index, length: 1)) }
                    }
                }
                i -= 1
            }
        }
        return nil
    }

    /// The pair for a caret: the bracket just before it, else the one just after it. Nothing for a selection.
    static func pair(in text: NSString, caret selection: NSRange) -> (NSRange, NSRange)? {
        guard selection.length == 0 else { return nil }
        return pair(in: text, at: selection.location - 1) ?? pair(in: text, at: selection.location)
    }

    /// An odd number of backslashes right before `index` escapes it.
    private static func isEscaped(_ text: NSString, _ index: Int) -> Bool {
        var count = 0
        var i = index - 1
        while i >= 0, text.character(at: i) == 0x5C { count += 1; i -= 1 }
        return count % 2 == 1
    }
}
