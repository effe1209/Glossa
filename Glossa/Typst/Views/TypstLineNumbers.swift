//
//  TypstLineNumbers.swift
//  Glossa
//
//  The numbers in the left margin of the Typst source: the pure counting (which line a character is on) kept apart
//  from the drawing, so it can be tested without a window.
//

import Foundation

enum TypstLineNumbers {
    /// The UTF-16 offset at which each line starts (line 1 first). A text ending in a newline has a last, empty line.
    static func lineStarts(in text: NSString) -> [Int] {
        var starts = [0]
        var index = 0
        let length = text.length
        while index < length {
            let range = text.lineRange(for: NSRange(location: index, length: 0))
            let end = range.location + range.length
            if end < length || (end == length && end > range.location && isNewline(text.character(at: end - 1))) {
                starts.append(end)
            }
            index = max(end, index + 1)
        }
        return starts
    }

    private static func isNewline(_ unit: unichar) -> Bool { unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029 }

    /// The 1-based line holding `offset`.
    static func number(at offset: Int, starts: [Int]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }
}
