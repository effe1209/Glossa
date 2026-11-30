//
//  TextOffsets.swift
//  TypstCore
//
//  Converts between the three ways a position in a file is counted, in one place:
//
//    - **bytes** of the UTF-8 text: what Typst reports (diagnostics, highlighting, jumps);
//    - **UTF-16 code units**: what an `NSTextView` / `NSRange` / `NSString` uses;
//    - **line and column**: for people.
//
//  Doing this anywhere else, by hand, is how an emoji shifts every underline after it
//  (risk R10), so nothing outside this file should add or subtract offsets.
//
//  A `TextOffsets` is built from one version of a file's text and is only right for it:
//  build a new one when the text changes. Building costs one pass over the text and a little
//  memory per non-ASCII character; after that every conversion is a binary search, so a
//  megabyte of Japanese text converts as fast as a short ASCII file. An all-ASCII text needs
//  no table at all.
//
//  Two kinds of API:
//    - the **strict** ones return `nil` for a position that is out of range or falls *inside*
//      a character (a byte in the middle of "é", a UTF-16 unit between the halves of an emoji);
//    - the **clamped** ones never fail: they clamp to the text and move a start earlier and an
//      end later to the nearest character boundary, so a stray offset still underlines
//      something sensible instead of crashing the editor.
//
//  Lines are Typst's: a break is `\n`, `\r\n`, `\r`, vertical tab, form feed, U+0085, U+2028 or
//  U+2029, so line numbers agree with the ones Typst itself prints. The line count is one more
//  than the number of breaks, so a text ending in a break ends with an empty line.
//

import Foundation

public struct LineColumn: Equatable, Hashable, Sendable {
    /// Starting at 1.
    public let line: Int
    /// Starting at 1, in UTF-16 code units: the column an `NSTextView` selection needs.
    public let utf16Column: Int
    /// Starting at 1, in Unicode scalars: how Typst counts columns, so it matches what the
    /// Typst command line prints.
    public let scalarColumn: Int
}

public struct TextOffsets: Sendable {
    /// Length of the text in UTF-8 bytes.
    public let byteCount: Int
    /// Length of the text in UTF-16 code units.
    public let utf16Count: Int

    /// One entry per character that is not a single byte (so it is not ASCII), in order.
    private struct Wide: Sendable {
        var byteStart: Int
        var utf16Start: Int
        /// How many characters outside the BMP (two UTF-16 units each) come before this one.
        var astralBefore: Int
        var byteLength: UInt8
        var utf16Length: UInt8
    }

    private let wide: [Wide]
    /// Byte offset where each line starts and where its text ends (before its break).
    private let lineStarts: [Int]
    private let lineEnds: [Int]

    public init(_ text: String) {
        var wide = [Wide]()
        var byte = 0
        var utf16 = 0
        var astral = 0
        for scalar in text.unicodeScalars {
            let byteLength = scalar.value < 0x80 ? 1 : scalar.value < 0x800 ? 2 : scalar.value < 0x10000 ? 3 : 4
            let utf16Length = scalar.value >= 0x10000 ? 2 : 1
            if byteLength > 1 {
                wide.append(Wide(byteStart: byte, utf16Start: utf16, astralBefore: astral,
                                 byteLength: UInt8(byteLength), utf16Length: UInt8(utf16Length)))
            }
            byte += byteLength
            utf16 += utf16Length
            if utf16Length == 2 { astral += 1 }
        }
        self.wide = wide
        byteCount = byte
        utf16Count = utf16

        var starts = [0]
        var ends = [Int]()
        var copy = text
        copy.withUTF8 { bytes in
            var i = 0
            while i < bytes.count {
                let c = bytes[i]
                var length = 0
                switch c {
                case 0x0A, 0x0B, 0x0C: length = 1
                case 0x0D: length = (i + 1 < bytes.count && bytes[i + 1] == 0x0A) ? 2 : 1
                case 0xC2 where i + 1 < bytes.count && bytes[i + 1] == 0x85: length = 2
                case 0xE2 where i + 2 < bytes.count && bytes[i + 1] == 0x80 && (bytes[i + 2] == 0xA8 || bytes[i + 2] == 0xA9): length = 3
                default: break
                }
                if length > 0 {
                    ends.append(i)
                    starts.append(i + length)
                    i += length
                } else {
                    i += 1
                }
            }
            ends.append(bytes.count)
        }
        lineStarts = starts
        lineEnds = ends
    }

    // MARK: Bytes and UTF-16 units

    /// The index of the last wide character starting at or before `byte`, if any.
    private func wideIndex(byte: Int) -> Int? {
        var low = 0, high = wide.count
        while low < high {
            let mid = (low + high) / 2
            if wide[mid].byteStart <= byte { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }

    private func wideIndex(utf16: Int) -> Int? {
        var low = 0, high = wide.count
        while low < high {
            let mid = (low + high) / 2
            if wide[mid].utf16Start <= utf16 { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }

    /// The UTF-16 offset of the character boundary at `byte`, or nil if `byte` is out of range or
    /// inside a character.
    public func utf16Offset(forByte byte: Int) -> Int? {
        guard byte >= 0, byte <= byteCount else { return nil }
        guard let i = wideIndex(byte: byte) else { return byte }
        let w = wide[i]
        let end = w.byteStart + Int(w.byteLength)
        if byte < end { return byte == w.byteStart ? w.utf16Start : nil }
        return byte - (w.byteStart - w.utf16Start) - (Int(w.byteLength) - Int(w.utf16Length))
    }

    /// The byte offset of the character boundary at `utf16`, or nil if it is out of range or
    /// between the two halves of a surrogate pair.
    public func byteOffset(forUTF16 utf16: Int) -> Int? {
        guard utf16 >= 0, utf16 <= utf16Count else { return nil }
        guard let i = wideIndex(utf16: utf16) else { return utf16 }
        let w = wide[i]
        let end = w.utf16Start + Int(w.utf16Length)
        if utf16 < end { return utf16 == w.utf16Start ? w.byteStart : nil }
        return utf16 + (w.byteStart - w.utf16Start) + (Int(w.byteLength) - Int(w.utf16Length))
    }

    /// The UTF-16 range of a byte range, or nil if either end is out of range or inside a character.
    public func utf16Range(forBytes bytes: Range<Int>) -> Range<Int>? {
        guard let lower = utf16Offset(forByte: bytes.lowerBound), let upper = utf16Offset(forByte: bytes.upperBound) else { return nil }
        return lower..<upper
    }

    /// The byte range of a UTF-16 range, or nil if either end is out of range or inside a surrogate pair.
    public func byteRange(forUTF16 units: Range<Int>) -> Range<Int>? {
        guard let lower = byteOffset(forUTF16: units.lowerBound), let upper = byteOffset(forUTF16: units.upperBound) else { return nil }
        return lower..<upper
    }

    /// The `NSRange` of a byte range, or nil as for `utf16Range(forBytes:)`.
    public func nsRange(forBytes bytes: Range<Int>) -> NSRange? {
        utf16Range(forBytes: bytes).map { NSRange(location: $0.lowerBound, length: $0.count) }
    }

    /// The nearest character boundary at or before `byte`, clamped to the text.
    private func boundary(atOrBefore byte: Int) -> Int {
        let byte = min(max(byte, 0), byteCount)
        guard let i = wideIndex(byte: byte) else { return byte }
        let w = wide[i]
        return byte < w.byteStart + Int(w.byteLength) ? w.byteStart : byte
    }

    /// The nearest character boundary at or after `byte`, clamped to the text.
    private func boundary(atOrAfter byte: Int) -> Int {
        let byte = min(max(byte, 0), byteCount)
        guard let i = wideIndex(byte: byte) else { return byte }
        let w = wide[i]
        let end = w.byteStart + Int(w.byteLength)
        return byte == w.byteStart || byte >= end ? byte : end
    }

    /// The UTF-16 range of a byte range, never failing: clamped to the text, the start moved to the
    /// character boundary before it and the end to the one after it.
    public func clampedUTF16Range(forBytes bytes: Range<Int>) -> Range<Int> {
        let lower = utf16Offset(forByte: boundary(atOrBefore: bytes.lowerBound)) ?? 0
        let upper = utf16Offset(forByte: boundary(atOrAfter: bytes.upperBound)) ?? utf16Count
        return lower..<max(lower, upper)
    }

    // MARK: Lines and columns

    /// The number of lines: one more than the number of line breaks.
    public var lineCount: Int { lineStarts.count }

    /// The byte range of line `line` (starting at 1), without its line break, or nil if there is no such line.
    public func byteRange(ofLine line: Int) -> Range<Int>? {
        guard line >= 1, line <= lineCount else { return nil }
        return lineStarts[line - 1]..<lineEnds[line - 1]
    }

    private func lineIndex(byte: Int) -> Int {
        var low = 0, high = lineStarts.count
        while low < high {
            let mid = (low + high) / 2
            if lineStarts[mid] <= byte { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }

    /// The line and column of the character boundary at `byte`, or nil if it is out of range or
    /// inside a character. A position between the `\r` and `\n` of a `\r\n` is on the line that ends there.
    public func lineColumn(forByte byte: Int) -> LineColumn? {
        guard let utf16 = utf16Offset(forByte: byte) else { return nil }
        let index = lineIndex(byte: byte)
        let startByte = lineStarts[index]
        guard let startUTF16 = utf16Offset(forByte: startByte) else { return nil }
        let units = utf16 - startUTF16
        let astralInLine = astralCount(beforeByte: byte) - astralCount(beforeByte: startByte)
        return LineColumn(line: index + 1, utf16Column: units + 1, scalarColumn: units - astralInLine + 1)
    }

    /// The line and column of a UTF-16 offset, or nil if it is out of range or inside a surrogate pair.
    public func lineColumn(forUTF16 utf16: Int) -> LineColumn? {
        byteOffset(forUTF16: utf16).flatMap { lineColumn(forByte: $0) }
    }

    /// How many characters outside the BMP lie entirely before `byte` (a boundary).
    private func astralCount(beforeByte byte: Int) -> Int {
        guard let i = wideIndex(byte: byte) else { return 0 }
        let w = wide[i]
        let atOrAfterEnd = byte >= w.byteStart + Int(w.byteLength)
        return w.astralBefore + (atOrAfterEnd && w.utf16Length == 2 ? 1 : 0)
    }

    /// The byte offset of a position given as line and UTF-16 column (both starting at 1). The column
    /// may point at most just after the line's last character (before its break). Nil if the line or
    /// column does not exist, or the column falls between the two halves of a surrogate pair.
    public func byteOffset(line: Int, utf16Column column: Int) -> Int? {
        guard let range = byteRange(ofLine: line), column >= 1 else { return nil }
        guard let startUTF16 = utf16Offset(forByte: range.lowerBound),
              let endUTF16 = utf16Offset(forByte: range.upperBound) else { return nil }
        let target = startUTF16 + column - 1
        guard target <= endUTF16 else { return nil }
        return byteOffset(forUTF16: target)
    }
}

// MARK: - Conveniences for what the core reports

extension TypstLocation {
    /// The UTF-16 range of this location in the text of its file, clamped to it.
    public func utf16Range(in offsets: TextOffsets) -> Range<Int> {
        offsets.clampedUTF16Range(forBytes: start..<max(start, end))
    }

    /// The line and column where this location starts.
    public func lineColumn(in offsets: TextOffsets) -> LineColumn? {
        offsets.lineColumn(forByte: start)
    }
}

extension TypstHighlightSpan {
    /// The UTF-16 range of this span in the text it was computed from, clamped to it.
    public func utf16Range(in offsets: TextOffsets) -> Range<Int> {
        offsets.clampedUTF16Range(forBytes: start..<max(start, end))
    }
}
