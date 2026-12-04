//
//  TypstListContinuation.swift
//  Glossa
//
//  Return inside a Typst list: after a `-`, `+` or `1.` item it starts the next item at the same
//  indentation (a numbered item takes the next number); on an empty item it removes the marker and
//  leaves the list. A pure rule that answers with one `TypstAutoEdit.Edit` (one undo step), or nil when the
//  line is not a list item, the caret is not in the item's text, or a bracket rule should decide.
//
//  Offsets are UTF-16 units of the text, as in `NSTextView`.
//

import Foundation

enum TypstListContinuation {
    /// A list item's start: indentation, marker, and the space after it.
    private struct Marker {
        let indent: String
        let symbol: String      // "-", "+" or "12."
        let gap: String
        /// Up to and including the first space after the symbol: a caret from here on is in the item's text,
        /// even when it sits among the spaces of an item that has none.
        var length: Int { (indent as NSString).length + (symbol as NSString).length + 1 }

        /// The marker of the item that follows this one.
        var next: String {
            guard symbol.hasSuffix("."), let number = Int(symbol.dropLast()) else { return symbol }
            return "\(number + 1)."
        }
    }

    private static let pattern = try! NSRegularExpression(pattern: #"^([ \t]*)(-|\+|\d+\.)([ \t]+)"#)

    private static func marker(of line: String) -> Marker? {
        let ns = line as NSString
        guard let match = pattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Marker(indent: ns.substring(with: match.range(at: 1)),
                      symbol: ns.substring(with: match.range(at: 2)),
                      gap: ns.substring(with: match.range(at: 3)))
    }

    static func newline(in text: NSString, selection: NSRange) -> TypstAutoEdit.Edit? {
        let lineRange = text.lineRange(for: NSRange(location: selection.location, length: 0))
        var contentRange = lineRange
        while contentRange.length > 0, ["\n", "\r"].contains(text.substring(with: NSRange(location: NSMaxRange(contentRange) - 1, length: 1))) {
            contentRange.length -= 1
        }
        let line = text.substring(with: contentRange)
        guard let marker = marker(of: line) else { return nil }
        let caretInLine = selection.location - lineRange.location
        // Before the end of the marker, Return is an ordinary newline.
        guard caretInLine >= marker.length, NSMaxRange(selection) <= NSMaxRange(contentRange) else { return nil }

        let textStart = lineRange.location + marker.length
        let before = text.substring(with: NSRange(location: textStart, length: selection.location - textStart))
        let after = text.substring(with: NSRange(location: NSMaxRange(selection), length: NSMaxRange(contentRange) - NSMaxRange(selection)))
        let blank = { (s: String) in s.allSatisfy { $0 == " " || $0 == "\t" } }

        if selection.length == 0, blank(before), blank(after) {
            // An empty item: the marker goes, and the list ends.
            return TypstAutoEdit.Edit(range: contentRange, text: "",
                                      selection: NSRange(location: lineRange.location, length: 0))
        }
        // A bracket the caret opens or sits in is the auto-edit's to handle.
        if let last = before.last(where: { $0 != " " && $0 != "\t" }), TypstAutoEdit.pairs[last] != nil { return nil }

        let insertion = "\n" + marker.indent + marker.next + marker.gap
        return TypstAutoEdit.Edit(range: selection, text: insertion,
                                  selection: NSRange(location: selection.location + (insertion as NSString).length, length: 0))
    }
}
