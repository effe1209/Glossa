//
//  TypstDiagnosticUnderlines.swift
//  Glossa
//
//  Underlines in the source the places the compiler complained about: red for an error, yellow for a
//  warning, an error winning where they overlap. Like the syntax colors it only sets attributes on the
//  text view's storage (here the underline), so the text, the selection and the undo history never change.
//
//  The ranges belong to one compilation. Attributes travel with the characters they sit on, so typing
//  moves an underline along with its text; what typing must undo is the underline a new character
//  inherits from its neighbor, and that is stripped. A new result (a new `generation`) replaces all of
//  them; the same result handed in again, as the view is redrawn for every key, does nothing. An undo or
//  a reload makes the stored ranges meaningless, so the underlines go until the next result.
//

import AppKit

/// One range of the source the compiler complained about, in UTF-16 units.
struct TypstDiagnosticMark: Equatable, Sendable {
    var range: Range<Int>
    var isError: Bool
}

/// The marks of one compilation. A new `generation` is a new result.
struct TypstUnderlineSet: Equatable, Sendable {
    var generation: UInt64
    var marks: [TypstDiagnosticMark]

    static let empty = TypstUnderlineSet(generation: 0, marks: [])
}

@MainActor
final class TypstDiagnosticUnderlines {
    private weak var textView: NSTextView?
    /// The generation whose underlines are on the text, or whose absence is deliberate (see `discard`).
    private var settledGeneration: UInt64?

    func attach(_ textView: NSTextView) { self.textView = textView }

    static func color(isError: Bool) -> NSColor { isError ? .systemRed : .systemYellow }

    /// Underlines `set`, unless that result is already on the text (or was ruled out by `discard`).
    func apply(_ set: TypstUnderlineSet) {
        guard set.generation != settledGeneration, let storage = textView?.textStorage else { return }
        settledGeneration = set.generation
        let length = storage.length
        storage.beginEditing()
        storage.removeAttribute(.underlineStyle, range: NSRange(location: 0, length: length))
        storage.removeAttribute(.underlineColor, range: NSRange(location: 0, length: length))
        // Warnings first, so an error underlines over one.
        for isError in [false, true] {
            for mark in set.marks where mark.isError == isError {
                guard let range = Self.visibleRange(of: mark.range, in: storage.string as NSString) else { continue }
                storage.addAttributes([
                    .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                    .underlineColor: Self.color(isError: isError),
                ], range: range)
            }
        }
        storage.endEditing()
    }

    /// The text changed under the stored ranges (an undo): the underlines go. The result they came from
    /// stays settled, so redrawing the view does not bring them back; the next result does.
    func clear() {
        guard let storage = textView?.textStorage else { return }
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.underlineStyle, range: all)
        storage.removeAttribute(.underlineColor, range: all)
        storage.endEditing()
    }

    /// The text was replaced (a reload): the underlines go, and so does the result handed in with it, whose
    /// ranges were made for other text. The next result is drawn.
    func discard(through generation: UInt64) {
        settledGeneration = generation
        clear()
    }

    /// `inserted` is new text: it takes no underline from its neighbor.
    func textEdited(inserted: NSRange) {
        guard let storage = textView?.textStorage else { return }
        let range = NSIntersectionRange(inserted, NSRange(location: 0, length: storage.length))
        guard range.length > 0 else { return }
        storage.beginEditing()
        storage.removeAttribute(.underlineStyle, range: range)
        storage.removeAttribute(.underlineColor, range: range)
        storage.endEditing()
    }

    /// The range to underline: clamped to the text, and a range with nothing in it (an error at the end of
    /// the file, or between two characters) widened to the character beside it so there is something to see.
    static func visibleRange(of range: Range<Int>, in text: NSString) -> NSRange? {
        let length = text.length
        guard length > 0 else { return nil }
        var start = min(max(0, range.lowerBound), length)
        var end = min(max(start, range.upperBound), length)
        if start == end {
            if start < length { end = start + 1 } else { start = end - 1 }
        }
        // Not just a line break: nothing shows there.
        if end - start == 1, text.character(at: start) == 0x0A {
            guard start > 0, text.character(at: start - 1) != 0x0A else { return nil }
            start -= 1; end -= 1
        }
        return NSRange(location: start, length: end - start)
    }
}
