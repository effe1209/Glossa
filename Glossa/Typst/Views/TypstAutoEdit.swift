//
//  TypstAutoEdit.swift
//  Glossa
//
//  The editing help of the Typst source, as pure rules: Return keeps the indentation of the line (one
//  level deeper after an opening bracket, and a bracket pair the caret sits in opens onto its own line);
//  an opening bracket or quote brings its closer; typing a closer in front of the same closer steps over
//  it; Backspace between a pair removes both. Each rule answers with one `Edit`, so the view applies it
//  as one undo step. `nil` means the rule has nothing to say and the key does what it always does.
//
//  Offsets are UTF-16 units of the text, as in `NSTextView`.
//

import Foundation

enum TypstAutoEdit {
    /// One replacement of the text and where the selection goes after it.
    struct Edit: Equatable {
        var range: NSRange
        var text: String
        var selection: NSRange
    }

    static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
    private static let closers: Set<Character> = [")", "]", "}"]

    /// What one level of indentation is: a tab where the line is indented with tabs, two spaces otherwise.
    static func indentUnit(for indent: String) -> String { indent.contains("\t") ? "\t" : "  " }

    // MARK: Return

    /// Return at `selection` (a selection is replaced).
    static func newline(in text: NSString, selection: NSRange) -> Edit {
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let indent = leadingWhitespace(of: text, in: line, upTo: selection.location)
        let unit = indentUnit(for: indent)
        let before = lastNonSpace(in: text, before: selection.location, lineStart: line.location)
        let after = character(in: text, at: NSMaxRange(selection))
        let opensBlock = before.flatMap { pairs[$0] } != nil
        if let opener = before, let closer = pairs[opener], opensBlock, after == closer {
            // `{|}` becomes the block on its own line and the closer under the opener.
            let inner = "\n" + indent + unit
            let replacement = inner + "\n" + indent
            return Edit(range: selection, text: replacement,
                        selection: NSRange(location: selection.location + (inner as NSString).length, length: 0))
        }
        let replacement = "\n" + indent + (opensBlock ? unit : "")
        return Edit(range: selection, text: replacement,
                    selection: NSRange(location: selection.location + (replacement as NSString).length, length: 0))
    }

    // MARK: Typing

    /// A single typed character `typed` at `selection`.
    static func typing(_ typed: Character, in text: NSString, selection: NSRange) -> Edit? {
        let next = character(in: text, at: NSMaxRange(selection))
        let previous = selection.location > 0 ? character(in: text, at: selection.location - 1) : nil
        if let closer = pairs[typed] {
            if selection.length > 0 {
                // The selection is wrapped, and stays selected inside the pair.
                let selected = text.substring(with: selection)
                return Edit(range: selection, text: "\(typed)\(selected)\(closer)",
                            selection: NSRange(location: selection.location + 1, length: selection.length))
            }
            // Not in front of a word: `(` before text is just a bracket.
            guard next == nil || next!.isWhitespace || closers.contains(next!) || next == "\"" else { return nil }
            return Edit(range: selection, text: "\(typed)\(closer)",
                        selection: NSRange(location: selection.location + 1, length: 0))
        }
        if closers.contains(typed), selection.length == 0, next == typed {
            return Edit(range: NSRange(location: selection.location, length: 0), text: "",
                        selection: NSRange(location: selection.location + 1, length: 0))
        }
        if typed == "\"" {
            if selection.length == 0, next == "\"" {
                return Edit(range: NSRange(location: selection.location, length: 0), text: "",
                            selection: NSRange(location: selection.location + 1, length: 0))
            }
            if selection.length > 0 {
                let selected = text.substring(with: selection)
                return Edit(range: selection, text: "\"\(selected)\"",
                            selection: NSRange(location: selection.location + 1, length: selection.length))
            }
            // After a letter or digit (an inch mark, a closing quote) and before one, it is a lone quote.
            if let previous, previous.isLetter || previous.isNumber || previous == "\\" { return nil }
            guard next == nil || next!.isWhitespace || closers.contains(next!) else { return nil }
            return Edit(range: selection, text: "\"\"", selection: NSRange(location: selection.location + 1, length: 0))
        }
        return nil
    }

    // MARK: Backspace

    /// Backspace with the caret between a bracket pair or a pair of quotes removes both.
    static func backspace(in text: NSString, selection: NSRange) -> Edit? {
        guard selection.length == 0, selection.location > 0,
              let before = character(in: text, at: selection.location - 1),
              let after = character(in: text, at: selection.location) else { return nil }
        guard pairs[before] == after || (before == "\"" && after == "\"") else { return nil }
        return Edit(range: NSRange(location: selection.location - 1, length: 2), text: "",
                    selection: NSRange(location: selection.location - 1, length: 0))
    }

    // MARK: Reading the text

    // MARK: Tab and Shift-Tab on lines

    /// The lines a selection touches: whole lines, without the last one when the selection ends exactly at its start.
    static func touchedLines(in text: NSString, selection: NSRange) -> NSRange {
        var end = NSMaxRange(selection)
        if selection.length > 0, end > selection.location, end <= text.length,
           text.lineRange(for: NSRange(location: end, length: 0)).location == end {
            end -= 1
        }
        let first = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let last = text.lineRange(for: NSRange(location: min(end, text.length), length: 0))
        return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
    }

    /// Tab on a selection that spans several lines indents each of them by one level; nil for a caret or a selection
    /// inside one line, where Tab types as always.
    static func indent(in text: NSString, selection: NSRange) -> Edit? {
        let block = touchedLines(in: text, selection: selection)
        let first = text.lineRange(for: NSRange(location: selection.location, length: 0))
        guard NSMaxRange(first) < NSMaxRange(block) else { return nil }
        return shifted(text: text, selection: selection, block: block, outdent: false)
    }

    /// Shift-Tab takes one level of indentation off each line the selection (or the caret) touches; nil when none has any.
    static func outdent(in text: NSString, selection: NSRange) -> Edit? {
        let block = touchedLines(in: text, selection: selection)
        return shifted(text: text, selection: selection, block: block, outdent: true)
    }

    private static func shifted(text: NSString, selection: NSRange, block: NSRange, outdent: Bool) -> Edit? {
        let original = text.substring(with: block)
        let unit = indentUnit(for: original.split(separator: "\n", omittingEmptySubsequences: true)
            .map { String($0.prefix { $0 == " " || $0 == "\t" }) }.first { !$0.isEmpty } ?? "")
        var result = ""
        var deltas: [(start: Int, delta: Int)] = []
        var cursor = block.location
        let pieces = original.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, piece) in pieces.enumerated() {
            let line = String(piece)
            let isLast = index == pieces.count - 1
            if isLast && line.isEmpty { break }
            var changed = line
            if outdent {
                if line.hasPrefix("\t") { changed.removeFirst() }
                else { var n = 0; while n < unit.count, changed.hasPrefix(" ") { changed.removeFirst(); n += 1 } }
            } else if !line.allSatisfy({ $0 == "\r" }) {   // an empty (or CR-only) line stays empty
                changed = unit + line
            }
            deltas.append((cursor, (changed as NSString).length - (line as NSString).length))
            result += changed
            if !isLast { result += "\n" }
            cursor += (line as NSString).length + 1
        }
        guard result != original else { return nil }
        func moved(_ offset: Int) -> Int {
            var shift = 0
            for (start, delta) in deltas where start <= offset {
                // A position inside the removed indentation goes to the line's start.
                shift += delta < 0 ? -min(-delta, offset - start) : delta
            }
            return offset + shift
        }
        let newStart = moved(selection.location)
        let newEnd = selection.length == 0 ? newStart : moved(NSMaxRange(selection))
        return Edit(range: block, text: result, selection: NSRange(location: newStart, length: max(0, newEnd - newStart)))
    }

    private static func character(in text: NSString, at index: Int) -> Character? {
        guard index >= 0, index < text.length else { return nil }
        let range = text.rangeOfComposedCharacterSequence(at: index)
        return text.substring(with: range).first
    }

    /// The spaces and tabs that start `line`, cut at the caret: a caret inside the indentation takes only
    /// what is before it.
    private static func leadingWhitespace(of text: NSString, in line: NSRange, upTo caret: Int) -> String {
        var end = line.location
        let limit = min(NSMaxRange(line), caret)
        while end < limit {
            let c = text.character(at: end)
            guard c == 0x20 || c == 0x09 else { break }
            end += 1
        }
        return text.substring(with: NSRange(location: line.location, length: end - line.location))
    }

    /// The last character before the caret on its line that is not a space or tab.
    private static func lastNonSpace(in text: NSString, before caret: Int, lineStart: Int) -> Character? {
        var index = caret - 1
        while index >= lineStart {
            let c = text.character(at: index)
            if c != 0x20 && c != 0x09 { return character(in: text, at: index) }
            index -= 1
        }
        return nil
    }
}
