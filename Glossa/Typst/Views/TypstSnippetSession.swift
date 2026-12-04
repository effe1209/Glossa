//
//  TypstSnippetSession.swift
//  Glossa
//
//  The placeholders of a snippet that has just been inserted, as pure values: where they are, which one
//  Tab is on, and how they follow the text while the reader fills them in. Typing in a placeholder grows
//  or shrinks it and moves the ones after it; an edit that cuts across a placeholder's edge ends the
//  session. Offsets are UTF-16 units of the text, as in `NSTextView`.
//

import Foundation

struct TypstSnippetSession: Equatable {
    /// The whole inserted text.
    private(set) var span: NSRange
    /// Where the placeholders are, in reading order. An empty one is a place for the caret.
    private(set) var placeholders: [NSRange]
    /// The one Tab is on.
    private(set) var index: Int

    /// Nil when the snippet has no placeholder: there is nothing to walk through.
    init?(span: NSRange, placeholders: [NSRange], current: Int = 0) {
        guard !placeholders.isEmpty else { return nil }
        self.span = span
        self.placeholders = placeholders
        index = min(max(0, current), placeholders.count - 1)
    }

    var current: NSRange { placeholders[index] }
    /// Where the caret goes when the walk is over: the end of the inserted text.
    var end: NSRange { NSRange(location: NSMaxRange(span), length: 0) }

    enum Move: Equatable {
        /// Select this placeholder.
        case select(NSRange)
        /// Past the last one: the session is over, and the caret goes here.
        case finish(NSRange)
    }

    // MARK: Walking

    mutating func next() -> Move {
        guard index + 1 < placeholders.count else { return .finish(end) }
        index += 1
        return .select(current)
    }

    /// The previous placeholder; the first one stays where it is.
    mutating func previous() -> NSRange {
        if index > 0 { index -= 1 }
        return current
    }

    /// Whether `selection` is still inside the inserted text, so that the session goes on.
    func allows(selection: NSRange) -> Bool {
        selection.location >= span.location && NSMaxRange(selection) <= NSMaxRange(span)
    }

    /// The reader clicked into a placeholder: Tab goes on from it.
    mutating func follow(selection: NSRange) {
        // The same range first: an empty placeholder right after another one lies inside the one before it too.
        if let exact = placeholders.firstIndex(of: selection) {
            index = exact
        } else if let found = placeholders.firstIndex(where: { selection.location >= $0.location && NSMaxRange(selection) <= NSMaxRange($0) }) {
            index = found
        }
    }

    // MARK: Following the text

    /// `range` of the text was replaced by `replacementLength` units. Returns false when the edit cuts across a
    /// placeholder's edge or the inserted text's, which ends the session; true when everything followed.
    mutating func noteEdit(range: NSRange, replacementLength: Int) -> Bool {
        let delta = replacementLength - range.length
        let start = range.location, end = NSMaxRange(range)

        func moved(_ r: NSRange, owns: Bool) -> NSRange? {
            let rs = r.location, re = NSMaxRange(r)
            if range.length == 0 {
                // An insertion at a placeholder's edge belongs to it only when the reader is in it.
                if start < rs || (start == rs && !owns) { return NSRange(location: rs + delta, length: r.length) }
                if start > re || (start == re && !owns) { return r }
                return NSRange(location: rs, length: r.length + delta)
            }
            if end <= rs { return NSRange(location: rs + delta, length: r.length) }
            if start >= re { return r }
            if start >= rs && end <= re { return NSRange(location: rs, length: r.length + delta) }
            return nil
        }

        let cur = current
        let touchesCurrent = range.length == 0 && start >= cur.location && start <= NSMaxRange(cur)
        var next: [NSRange] = []
        for (i, placeholder) in placeholders.enumerated() {
            guard let r = moved(placeholder, owns: i == index) else { return false }
            next.append(r)
        }
        guard let newSpan = moved(span, owns: touchesCurrent) else { return false }
        placeholders = next
        span = newSpan
        return true
    }
}
