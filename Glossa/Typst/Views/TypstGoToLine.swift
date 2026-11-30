//
//  TypstGoToLine.swift
//  Glossa
//
//  What "Go to Line" accepts in a Typst tab. A line is what the editor shows and Typst counts: a text
//  ending in a line break does not have a further, empty line to jump to (the cursor can sit there, but
//  nobody asks for it by number), and an empty text has one.
//

import Foundation
import TypstCore

enum TypstGoToLine {
    /// The number of lines a jump can name.
    static func lineCount(in text: String) -> Int {
        let lines = TextOffsets(text).lineCount
        return text.hasSuffix("\n") && lines > 1 ? lines - 1 : max(1, lines)
    }

    /// Nil if `line` (1-based) exists in `text`, else the message for the dialog.
    static func problem(with line: Int, in text: String) -> String? {
        let count = lineCount(in: text)
        guard line >= 1, line <= count else { return "Line must be between 1 and \(count)." }
        return nil
    }
}
