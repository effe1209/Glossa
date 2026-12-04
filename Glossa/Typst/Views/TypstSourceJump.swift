//
//  TypstSourceJump.swift
//  Glossa
//
//  From a click in the preview to a selection in the source, as pure rules: which clicks ask for it (a double
//  click, or ⌘-click as the alternative), where the click is in the terms the compiler reads (points from the
//  page's top-left; PDF space has its origin at the bottom-left), and what the source selects once the compiler
//  has said where the text came from (the word on that spot, or the line when it is not on a word).
//  Offsets are UTF-16 units of the text, as in `NSTextView`.
//

import CoreGraphics
import Foundation

/// A place in the source to select, asked for by the preview; a new `token` asks again for the same one.
struct TypstSourceJumpRequest: Equatable {
    var range: Range<Int>?
    var token: Int
}

enum TypstSourceJump {
    /// A double click, or a click with ⌘ held: both ask the source to show where this came from.
    static func isJumpGesture(clickCount: Int, commandDown: Bool) -> Bool { clickCount == 2 || commandDown }

    /// The click at `point` of a page whose bounds are `pageBounds` (PDF space), as the compiler reads it: points
    /// from the page's top-left corner.
    static func typstPoint(forPDFPoint point: CGPoint, pageBounds: CGRect) -> (x: Double, y: Double) {
        (Double(point.x - pageBounds.minX), Double(pageBounds.maxY - point.y))
    }

    /// What the source selects for a jump to `offset` of `text`: the word at that spot, or the one that ends
    /// right before it; where there is no word, the line (an empty line is a place for the caret). Nil when
    /// `offset` is not in the text.
    static func range(in text: String, offset: Int) -> Range<Int>? {
        let ns = text as NSString
        guard offset >= 0, offset <= ns.length else { return nil }

        func isWordUnit(_ index: Int) -> Bool {
            guard index >= 0, index < ns.length, let scalar = Unicode.Scalar(ns.character(at: index)) else { return false }
            let c = Character(scalar)
            return c.isLetter || c.isNumber || c == "_"
        }

        var anchor: Int?
        if isWordUnit(offset) { anchor = offset } else if isWordUnit(offset - 1) { anchor = offset - 1 }
        if let anchor {
            var start = anchor, end = anchor + 1
            while isWordUnit(start - 1) { start -= 1 }
            while isWordUnit(end) { end += 1 }
            return start..<end
        }

        let line = ns.lineRange(for: NSRange(location: offset, length: 0))
        var end = NSMaxRange(line)
        while end > line.location, [10, 13].contains(ns.character(at: end - 1)) { end -= 1 }
        return end > line.location ? line.location..<end : offset..<offset
    }
}
