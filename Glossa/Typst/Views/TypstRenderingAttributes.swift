//
//  TypstRenderingAttributes.swift
//  Glossa
//
//  How the Typst source is colored: the syntax colors are TextKit 2 rendering attributes, not attributes of
//  the text storage. (Underlines and Find's matches are drawn by the text view itself: rendering attributes
//  do not draw them.) A change to the storage's
//  attributes invalidates the layout, and TextKit then re-estimates the height of every line it has not
//  laid out: the text under the caret moved and the view jumped after each pass of the coloring.
//  Rendering attributes only change how a line is drawn. They travel with the text they sit on (an
//  insertion before moves them along) and text inserted into or beside them does not take them.
//

import AppKit

extension NSTextView {
    /// The text range of `range` (UTF-16 units), or nil if it is outside the text.
    func renderingTextRange(_ range: NSRange) -> NSTextRange? {
        guard let content = textLayoutManager?.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: range.location),
              let end = content.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// Draws `range` with `attributes` on top of what it already has.
    func addRenderingAttributes(_ attributes: [NSAttributedString.Key: Any], over range: NSRange) {
        guard let layout = textLayoutManager, let textRange = renderingTextRange(range) else { return }
        for (key, value) in attributes { layout.addRenderingAttribute(key, value: value, for: textRange) }
        redraw(textRange)
    }

    /// Takes `keys` off `range`.
    func removeRenderingAttributes(_ keys: [NSAttributedString.Key], over range: NSRange) {
        guard let layout = textLayoutManager, let textRange = renderingTextRange(range) else { return }
        for key in keys { layout.removeRenderingAttribute(key, for: textRange) }
        redraw(textRange)
    }

    /// Rendering attributes are drawn only when the view is told they changed. (`invalidateRenderingAttributes`
    /// is not it: it throws the attributes away to have them validated again.)
    private func redraw(_ textRange: NSTextRange) {
        needsDisplay = true
    }

    /// The value of a rendering attribute at a character, nil if it has none.
    func renderingAttribute(_ key: NSAttributedString.Key, at location: Int) -> Any? {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let point = content.location(content.documentRange.location, offsetBy: location) else { return nil }
        var found: Any?
        layout.enumerateRenderingAttributes(from: point, reverse: false) { _, attributes, range in
            if range.contains(point) { found = attributes[key] }
            return false
        }
        return found
    }

    /// The whole text, for clearing.
    var fullTextRange: NSRange { NSRange(location: 0, length: (string as NSString).length) }
}
