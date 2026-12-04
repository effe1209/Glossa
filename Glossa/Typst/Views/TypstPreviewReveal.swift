//
//  TypstPreviewReveal.swift
//  Glossa
//
//  From the cursor in the source to a place in the preview, as pure rules. The compiler knows where text landed
//  only for text the layout kept: a cursor in a blank line or a comment leads nowhere, so the places to ask about
//  are the cursor, then its line's first character, then the lines around it, nearest first. And the preview is
//  moved so that the place ends up in the middle of the view, not at its top edge. Offsets are UTF-16 units of the
//  text, as in `NSTextView`; points in PDF space have their origin at the bottom-left of the page.
//

import CoreGraphics
import Foundation

enum TypstPreviewReveal {
    /// How many lines each way from the cursor's are tried.
    static let reach = 12

    /// The offsets to ask the compiler about, in order, without repeats: the cursor, the first character of its line's text,
    /// then the first character of the text of the line above, the line below, two above, two below, and so on up to
    /// `reach` lines each way. Blank lines are not asked about.
    static func candidateOffsets(in text: String, cursor: Int, reach: Int = TypstPreviewReveal.reach) -> [Int] {
        let ns = text as NSString
        guard cursor >= 0, cursor <= ns.length else { return [] }

        // The first non-blank character of every line that has one, by line.
        var lineStarts: [Int] = []
        var firsts: [Int?] = []
        var location = 0
        while location < ns.length {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            lineStarts.append(line.location)
            var first: Int?
            var i = line.location
            while i < NSMaxRange(line) {
                let unit = ns.character(at: i)
                if unit == 10 || unit == 13 { break }
                if unit != 32 && unit != 9 { first = i; break }
                i += 1
            }
            firsts.append(first)
            location = NSMaxRange(line)
        }
        // An empty text, or one that ends in a line break, has a last empty line: the cursor can sit on it.
        if ns.length == 0 || [10, 13].contains(ns.character(at: ns.length - 1)) {
            lineStarts.append(ns.length)
            firsts.append(nil)
        }

        let current = (lineStarts.lastIndex { $0 <= cursor }) ?? 0
        var result: [Int] = [cursor]
        func add(_ offset: Int?) { if let offset, !result.contains(offset) { result.append(offset) } }
        add(firsts[current])
        if reach > 0 {
            for distance in 1...reach {
                if current - distance >= 0 { add(firsts[current - distance]) }
                if current + distance < firsts.count { add(firsts[current + distance]) }
            }
        }
        return result
    }

    /// The point (PDF space) to put at the top of the view so that `typstX`, `typstY` (points from the page's top-left)
    /// ends in the middle of a view `visibleHeight` page units tall; the left edge of the page, so the view does not
    /// keep an earlier horizontal scroll that would hide the place.
    static func landingPoint(typstY: Double, pageBounds: CGRect, visibleHeight: CGFloat) -> CGPoint {
        let target = pageBounds.maxY - CGFloat(typstY)
        return CGPoint(x: pageBounds.minX, y: target + visibleHeight / 2)
    }
}
