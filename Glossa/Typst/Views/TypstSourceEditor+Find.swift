//
//  TypstSourceEditor+Find.swift
//  Glossa
//
//  The source editor as the place Find shows its matches and replaces them (`TypstFindTarget`). Matches
//  are a background the text view draws behind the text from spans that follow the text as it is edited, as it
//  draws the diagnostic underlines; the syntax colors are rendering attributes. Nothing touches the text, the
//  selection, the layout or the undo stack. The focused match is a stronger color and is scrolled into view.
//

import AppKit

extension TypstSourceEditorController: TypstFindTarget {
    static var findMatchColor: NSColor { TypstSourceTextView.matchColor }
    static var findCurrentColor: NSColor { TypstSourceTextView.currentMatchColor }

    func showFindMatches(_ ranges: [NSRange], current: Int?, scrollToCurrent: Bool) {
        guard let textView = textView as? TypstSourceTextView else { return }
        let length = (textView.string as NSString).length
        textView.matchSpans = ranges.enumerated().compactMap { index, range in
            let clamped = NSIntersectionRange(range, NSRange(location: 0, length: length))
            return clamped.length > 0 ? TypstMatchSpan(range: clamped, isCurrent: index == current) : nil
        }
        if scrollToCurrent, let current, ranges.indices.contains(current), let scrollView = textView.enclosingScrollView {
            center(ranges[current], in: scrollView)
        }
    }

    func clearFindMatches() {
        (textView as? TypstSourceTextView)?.matchSpans = []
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
}
