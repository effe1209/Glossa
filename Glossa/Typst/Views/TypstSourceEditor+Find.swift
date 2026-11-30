//
//  TypstSourceEditor+Find.swift
//  Glossa
//
//  The source editor as the place Find shows its matches and replaces them (`TypstFindTarget`). Matches
//  are a background color on the text, like the syntax colors and the diagnostic underlines are a
//  foreground color and an underline: attributes only, so the text, the selection and the undo stack are
//  not touched by showing them. The focused match is a stronger color and is scrolled into view.
//

import AppKit

extension TypstSourceEditorController: TypstFindTarget {
    static var findMatchColor: NSColor { NSColor.findHighlightColor.withAlphaComponent(0.45) }
    static var findCurrentColor: NSColor { NSColor.systemOrange.withAlphaComponent(0.6) }

    func showFindMatches(_ ranges: [NSRange], current: Int?, scrollToCurrent: Bool) {
        guard let textView, let storage = textView.textStorage else { return }
        let length = storage.length
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: length))
        for (index, range) in ranges.enumerated() {
            let clamped = NSIntersectionRange(range, NSRange(location: 0, length: length))
            guard clamped.length > 0 else { continue }
            storage.addAttribute(.backgroundColor, value: index == current ? Self.findCurrentColor : Self.findMatchColor,
                                 range: clamped)
        }
        storage.endEditing()
        if scrollToCurrent, let current, ranges.indices.contains(current), let scrollView = textView.enclosingScrollView {
            center(ranges[current], in: scrollView)
        }
    }

    func clearFindMatches() {
        guard let storage = textView?.textStorage else { return }
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    func replaceFindMatches(_ ranges: [NSRange], with string: String, actionName: String) -> Bool {
        guard let textView, let storage = textView.textStorage, !ranges.isEmpty,
              ranges.allSatisfy({ NSMaxRange($0) <= storage.length }) else { return false }
        let values = ranges.map { NSValue(range: $0) }
        guard textView.shouldChangeText(inRanges: values, replacementStrings: ranges.map { _ in string }) else { return false }
        storage.beginEditing()
        for range in ranges.reversed() { storage.replaceCharacters(in: range, with: string) }
        storage.endEditing()
        textView.didChangeText()
        buffer.undo.manager.setActionName(actionName)
        // Several places changed at once: the syntax colors are made again, and the underlines, whose ranges
        // no longer hold, wait for the next result.
        highlighter.highlightAll()
        underlines.clear()
        clearFindMatches()
        return true
    }

    /// New text next to a match does not take its background.
    func stripFindHighlight(inserted: NSRange) {
        guard let storage = textView?.textStorage else { return }
        let range = NSIntersectionRange(inserted, NSRange(location: 0, length: storage.length))
        guard range.length > 0 else { return }
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: range)
        storage.endEditing()
    }
}
