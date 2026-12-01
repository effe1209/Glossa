//
//  TypstDiagnosticUnderlines.swift
//  Glossa
//
//  Underlines in the source the places the compiler complained about: red for an error, yellow for a
//  warning, an error winning where they overlap. The text view draws them (`TypstSourceTextView`) from the
//  spans kept here: they are not attributes of the text, so the text, the selection, the layout and the undo
//  history never change. (Neither the storage's attributes, which make TextKit re-estimate the layout, nor
//  rendering attributes, which do not draw an underline, would do.)
//
//  The ranges belong to one compilation. Typing keeps them on their text (the text view moves the spans after
//  an edit, and the text it inserts is not underlined). A new result (a new `generation`) replaces all of them; the
//  same result handed in again, as the view is redrawn for every key, does nothing. An undo or a reload makes
//  the ranges meaningless, so the underlines go until the next result.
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

/// A span the text view draws an underline under, in UTF-16 units of its text.
struct TypstUnderlineSpan: Equatable {
    var range: NSRange
    var isError: Bool
}

@MainActor
final class TypstDiagnosticUnderlines {
    private weak var textView: TypstSourceTextView?
    /// The generation whose underlines are on the text, or whose absence is deliberate (see `discard`).
    private var settledGeneration: UInt64?

    func attach(_ textView: TypstSourceTextView) { self.textView = textView }

    static func color(isError: Bool) -> NSColor { isError ? .systemRed : .systemYellow }

    /// The spans being drawn, for tests.
    var spans: [TypstUnderlineSpan] { textView?.underlineSpans ?? [] }

    /// Underlines `set`, unless that result is already on the text (or was ruled out by `discard`).
    func apply(_ set: TypstUnderlineSet) {
        guard set.generation != settledGeneration, let textView else { return }
        settledGeneration = set.generation
        let nsText = textView.string as NSString
        // Warnings first, so an error is drawn over one.
        textView.underlineSpans = [false, true].flatMap { isError in
            set.marks.filter { $0.isError == isError }.compactMap { mark in
                Self.visibleRange(of: mark.range, in: nsText).map { TypstUnderlineSpan(range: $0, isError: isError) }
            }
        }
    }

    /// The text changed under the stored ranges (an undo): the underlines go. The result they came from
    /// stays settled, so redrawing the view does not bring them back; the next result does.
    func clear() { textView?.underlineSpans = [] }

    /// The text was replaced (a reload): the underlines go, and so does the result handed in with it, whose
    /// ranges were made for other text. The next result is drawn.
    func discard(through generation: UInt64) {
        settledGeneration = generation
        clear()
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
