//
//  TypstSnippetInsertion.swift
//  Glossa
//
//  Where and how a snippet goes into the text, as a pure plan: it takes the indentation of the line it is
//  inserted on, a block starts on a line of its own, and the text the reader selected goes into the snippet's
//  slot for it (a heading's title, a link's text) instead of being replaced, exactly as it was written. A snippet
//  with no such slot is inserted after the selection, so nothing the reader wrote is lost. Offsets are UTF-16
//  units.
//

import Foundation

enum TypstSnippetInsertion {
    struct Plan: Equatable {
        /// What is replaced: the selection when the snippet wraps it, otherwise an empty range after it.
        var range: NSRange
        var text: String
        /// Where the placeholders still to fill in are, relative to the start of `range`.
        var placeholders: [NSRange]
    }

    static func plan(for snippet: TypstSnippet, in text: NSString, selection: NSRange) -> Plan {
        let (template, templatePlaceholders) = snippet.expanded
        let wraps = snippet.selectionPlaceholder.flatMap { slot in
            selection.length > 0 && templatePlaceholders.indices.contains(slot) ? slot : nil
        }
        let replaced = wraps == nil ? NSRange(location: NSMaxRange(selection), length: 0) : selection

        // The line the snippet lands on: its indentation, and what stands before and after on it.
        let line = text.lineRange(for: NSRange(location: replaced.location, length: 0))
        let before = text.substring(with: NSRange(location: line.location, length: replaced.location - line.location))
        let indent = String(before.prefix { $0 == " " || $0 == "\t" })
        let lineEnd = NSMaxRange(line) - (text.substring(with: line).hasSuffix("\n") ? 1 : 0)
        let afterStart = NSMaxRange(replaced)
        let after = afterStart < lineEnd ? text.substring(with: NSRange(location: afterStart, length: lineEnd - afterStart)) : ""

        // The snippet's own lines keep the line's indentation.
        let indentLength = (indent as NSString).length
        let ns = template as NSString
        var newlinesBefore = [Int](repeating: 0, count: ns.length + 1)
        for i in 0..<ns.length { newlinesBefore[i + 1] = newlinesBefore[i] + (ns.character(at: i) == 10 ? 1 : 0) }
        func shifted(_ range: NSRange) -> NSRange {
            let inside = newlinesBefore[NSMaxRange(range)] - newlinesBefore[range.location]
            return NSRange(location: range.location + indentLength * newlinesBefore[range.location],
                           length: range.length + indentLength * inside)
        }
        var body = template.replacingOccurrences(of: "\n", with: "\n" + indent)
        var placeholders = templatePlaceholders.map(shifted)

        // The selection goes into its slot, untouched, and that placeholder is done.
        if let slot = wraps {
            let selected = text.substring(with: selection)
            let hole = placeholders[slot]
            let delta = (selected as NSString).length - hole.length
            body = (body as NSString).replacingCharacters(in: hole, with: selected)
            placeholders.remove(at: slot)
            placeholders = placeholders.map { $0.location > hole.location ? NSRange(location: $0.location + delta, length: $0.length) : $0 }
        }

        // A block stands on its own lines.
        var lead = ""
        var trail = ""
        if snippet.placement == .block {
            if before.contains(where: { $0 != " " && $0 != "\t" }) { lead = "\n" + indent }
            if after.contains(where: { $0 != " " && $0 != "\t" }) { trail = "\n" + indent }
        }
        let leadLength = (lead as NSString).length
        return Plan(range: replaced, text: lead + body + trail,
                    placeholders: placeholders.map { NSRange(location: $0.location + leadLength, length: $0.length) })
    }
}
