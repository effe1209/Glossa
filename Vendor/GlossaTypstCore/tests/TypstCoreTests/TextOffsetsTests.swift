import Foundation
import Testing
@testable import TypstCore

@Suite("TextOffsets")
struct TextOffsetsTests {
    // MARK: Helpers

    /// Every byte offset that is a character boundary, with the UTF-16 offset a plain
    /// walk over the scalars gives: the reference the real implementation is checked against.
    private func reference(_ text: String) -> [(byte: Int, utf16: Int)] {
        var result = [(byte: 0, utf16: 0)]
        var byte = 0, utf16 = 0
        for scalar in text.unicodeScalars {
            byte += String(scalar).utf8.count
            utf16 += String(scalar).utf16.count
            result.append((byte, utf16))
        }
        return result
    }

    private let newlines: Set<Unicode.Scalar> = ["\n", "\u{0B}", "\u{0C}", "\r", "\u{85}", "\u{2028}", "\u{2029}"]

    /// Line (from 1) and the scalar/UTF-16 columns (from 1) of every boundary, by a plain walk.
    private func referenceLines(_ text: String) -> [(byte: Int, line: Int, scalarColumn: Int, utf16Column: Int)] {
        let scalars = Array(text.unicodeScalars)
        var result = [(byte: Int, line: Int, scalarColumn: Int, utf16Column: Int)]()
        var byte = 0, line = 1, scalarColumn = 1, utf16Column = 1
        for (i, scalar) in scalars.enumerated() {
            result.append((byte, line, scalarColumn, utf16Column))
            byte += String(scalar).utf8.count
            if newlines.contains(scalar) {
                // The \r of a \r\n does not start a new line yet: the pair is one break.
                if scalar == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" {
                    scalarColumn += 1
                    utf16Column += 1
                } else {
                    line += 1
                    scalarColumn = 1
                    utf16Column = 1
                }
            } else {
                scalarColumn += 1
                utf16Column += String(scalar).utf16.count
            }
        }
        result.append((byte, line, scalarColumn, utf16Column))
        return result
    }

    // MARK: Typst's own line and column, recorded from the Typst command line (0.14.2)

    /// Texts with an error at `#xyz`; (name, text, byte offset of `#xyz`, line, column) as `typst compile`
    /// printed them. Typst counts the column in Unicode scalars.
    private static let typstOracle: [(String, String, Int, Int, Int)] = [
        ("lf", "a\nb\n#xyz", 4, 3, 1),
        ("crlf", "a\r\nb\r\n#xyz", 6, 3, 1),
        ("cr", "a\rb\r#xyz", 4, 3, 1),
        ("vertical tab and form feed", "a\u{0B}b\u{0C}#xyz", 4, 3, 1),
        ("next line", "a\u{85}b#xyz", 4, 2, 2),
        ("line and paragraph separators", "a\u{2028}b\u{2029}#xyz", 8, 3, 1),
        ("mixed breaks", "a\r\n\rb\n\r\n#xyz", 8, 5, 1),
        ("emoji and accent on the line", "😀é #xyz", 7, 1, 4),
        ("combining accent", "e\u{301}#xyz", 3, 1, 3),
        ("japanese", "日本語 #xyz", 10, 1, 5),
        ("zero-width joiner sequence", "👨\u{200D}👩 #xyz", 12, 1, 5),
    ]

    @Test(arguments: typstOracle)
    func lineAndColumnAgreeWithTheTypstCommandLine(_ name: String, _ text: String, _ byte: Int, _ line: Int, _ column: Int) throws {
        let position = try #require(TextOffsets(text).lineColumn(forByte: byte), "\(name)")
        #expect(position.line == line, "\(name)")
        #expect(position.scalarColumn == column, "\(name)")
    }

    // MARK: The twenty cases

    @Test func case01_anEmptyText() {
        let o = TextOffsets("")
        #expect((o.byteCount, o.utf16Count, o.lineCount) == (0, 0, 1))
        #expect(o.utf16Offset(forByte: 0) == 0)
        #expect(o.byteOffset(forUTF16: 0) == 0)
        #expect(o.lineColumn(forByte: 0) == LineColumn(line: 1, utf16Column: 1, scalarColumn: 1))
        #expect(o.utf16Offset(forByte: 1) == nil)
        #expect(o.byteRange(ofLine: 1) == 0..<0)
    }

    @Test func case02_asciiIsTheIdentity() {
        let o = TextOffsets("plain ASCII text")
        for i in 0...16 {
            #expect(o.utf16Offset(forByte: i) == i)
            #expect(o.byteOffset(forUTF16: i) == i)
        }
    }

    @Test func case03_aTwoByteCharacter() {
        let o = TextOffsets("aéb")   // a=1, é=2 bytes, b=1
        #expect([0, 1, 3, 4].map { o.utf16Offset(forByte: $0) } == [0, 1, 2, 3])
        #expect(o.utf16Offset(forByte: 2) == nil, "inside é")
    }

    @Test func case04_aThreeByteCharacter() {
        let o = TextOffsets("a日b€")
        #expect([0, 1, 4, 5, 8].map { o.utf16Offset(forByte: $0) } == [0, 1, 2, 3, 4])
        #expect(o.utf16Offset(forByte: 2) == nil && o.utf16Offset(forByte: 3) == nil)
    }

    @Test func case05_aCharacterOutsideTheBMPIsTwoUTF16Units() {
        let o = TextOffsets("a😀b")   // 😀 is 4 bytes, 2 UTF-16 units
        #expect([0, 1, 5, 6].map { o.utf16Offset(forByte: $0) } == [0, 1, 3, 4])
        #expect([2, 3, 4].map { o.utf16Offset(forByte: $0) } == [nil, nil, nil])
        #expect(o.byteOffset(forUTF16: 2) == nil, "between the two halves of the pair")
        #expect([0, 1, 3, 4].map { o.byteOffset(forUTF16: $0) } == [0, 1, 5, 6])
    }

    @Test func case06_everyWidthTogether() {
        let text = "a😀é日b"
        let o = TextOffsets(text)
        for pair in reference(text) {
            #expect(o.utf16Offset(forByte: pair.byte) == pair.utf16, "byte \(pair.byte)")
            #expect(o.byteOffset(forUTF16: pair.utf16) == pair.byte, "utf16 \(pair.utf16)")
        }
    }

    @Test func case07_outOfRangeIsNilAndTheEndIsValid() {
        let o = TextOffsets("aé")
        #expect(o.utf16Offset(forByte: -1) == nil)
        #expect(o.utf16Offset(forByte: 3) == 2, "the end of the text is a boundary")
        #expect(o.utf16Offset(forByte: 4) == nil)
        #expect(o.byteOffset(forUTF16: -1) == nil)
        #expect(o.byteOffset(forUTF16: 3) == nil)
        #expect(o.utf16Offset(forByte: Int.max) == nil && o.byteOffset(forUTF16: Int.min) == nil)
    }

    @Test func case08_combiningCharactersAreSeparateScalars() {
        let o = TextOffsets("e\u{301}x")   // e + combining acute: 1 + 2 bytes, 2 UTF-16 units
        #expect([0, 1, 3, 4].map { o.utf16Offset(forByte: $0) } == [0, 1, 2, 3])
        #expect(o.lineColumn(forByte: 4) == LineColumn(line: 1, utf16Column: 4, scalarColumn: 4))
    }

    @Test func case09_aZeroWidthJoinerSequence() {
        let o = TextOffsets("👨\u{200D}👩!")   // 4 + 3 + 4 bytes, 2 + 1 + 2 units
        #expect([0, 4, 7, 11, 12].map { o.utf16Offset(forByte: $0) } == [0, 2, 3, 5, 6])
        #expect(o.lineColumn(forByte: 12) == LineColumn(line: 1, utf16Column: 7, scalarColumn: 5))
    }

    @Test func case10_aFlagIsTwoRegionalIndicators() {
        let o = TextOffsets("🇮🇹.")   // two astral scalars
        #expect(o.utf16Count == 5 && o.byteCount == 9)
        #expect(o.lineColumn(forByte: 8) == LineColumn(line: 1, utf16Column: 5, scalarColumn: 3))
    }

    @Test func case11_crlfIsOneBreak() {
        let o = TextOffsets("a\r\nb\r\nc")
        #expect(o.lineCount == 3)
        #expect([o.byteRange(ofLine: 1), o.byteRange(ofLine: 2), o.byteRange(ofLine: 3)] == [0..<1, 3..<4, 6..<7])
        #expect(o.lineColumn(forByte: 6)?.line == 3)
    }

    @Test func case12_aPositionBetweenCRAndLFStaysOnTheLineThatEnds() {
        let o = TextOffsets("a\r\nb")
        #expect(o.lineColumn(forByte: 2) == LineColumn(line: 1, utf16Column: 3, scalarColumn: 3))
        #expect(o.lineColumn(forByte: 3)?.line == 2)
    }

    @Test func case13_aLoneCRAndALoneLFAreEachABreak() {
        #expect(TextOffsets("a\rb\nc").lineCount == 3)
        #expect(TextOffsets("a\n\rb").lineCount == 3, "LF then CR are two breaks, not one")
        #expect(TextOffsets("a\r\r\nb").lineCount == 3)
    }

    @Test func case14_everyBreakTypstKnows() {
        for (name, separator) in [("VT", "\u{0B}"), ("FF", "\u{0C}"), ("NEL", "\u{85}"), ("LS", "\u{2028}"), ("PS", "\u{2029}")] {
            let o = TextOffsets("a\(separator)b")
            #expect(o.lineCount == 2, "\(name)")
            #expect(o.lineColumn(forByte: 1 + separator.utf8.count)?.line == 2, "\(name)")
        }
    }

    @Test func case15_aTrailingBreakEndsWithAnEmptyLine() {
        let o = TextOffsets("a\nb\n")
        #expect(o.lineCount == 3)
        #expect(o.byteRange(ofLine: 3) == 4..<4)
        #expect(o.lineColumn(forByte: 4) == LineColumn(line: 3, utf16Column: 1, scalarColumn: 1))
    }

    @Test func case16_aTextThatIsOnlyBreaks() {
        let o = TextOffsets("\n\n\n")
        #expect(o.lineCount == 4)
        #expect((0...3).map { o.lineColumn(forByte: $0)?.line } == [1, 2, 3, 4])
    }

    @Test func case17_columnsAfterAnEmojiDifferByUnitAndScalar() {
        let o = TextOffsets("😀😀x")   // x is the 3rd scalar and starts at UTF-16 unit 4
        #expect(o.lineColumn(forByte: 8) == LineColumn(line: 1, utf16Column: 5, scalarColumn: 3))
    }

    @Test func case18_lineAndColumnRoundTripToABytePosition() {
        let text = "ab😀\nçd\r\n日"
        let o = TextOffsets(text)
        for pair in referenceLines(text) {
            guard let position = o.lineColumn(forByte: pair.byte) else { Issue.record("no position for \(pair.byte)"); continue }
            // A position between the \r and the \n of a \r\n has no column of its own to come back from.
            if o.byteRange(ofLine: position.line).map({ $0.upperBound < pair.byte }) == true { continue }
            #expect(o.byteOffset(line: position.line, utf16Column: position.utf16Column) == pair.byte, "byte \(pair.byte)")
        }
    }

    @Test func case19_aColumnPastTheEndOfTheLineOrOnANonexistentLineIsNil() {
        let o = TextOffsets("ab\ncd")
        #expect(o.byteOffset(line: 1, utf16Column: 3) == 2, "just after the last character")
        #expect(o.byteOffset(line: 1, utf16Column: 4) == nil, "beyond it")
        #expect(o.byteOffset(line: 3, utf16Column: 1) == nil)
        #expect(o.byteOffset(line: 0, utf16Column: 1) == nil && o.byteOffset(line: 1, utf16Column: 0) == nil)
        #expect(TextOffsets("😀").byteOffset(line: 1, utf16Column: 2) == nil, "between the halves of a pair")
    }

    @Test func case20_rangesAndNSRange() {
        let o = TextOffsets("a😀é")   // bytes: a 0..1, 😀 1..5, é 5..7
        #expect(o.utf16Range(forBytes: 1..<5) == 1..<3)
        #expect(o.byteRange(forUTF16: 1..<3) == 1..<5)
        #expect(o.nsRange(forBytes: 1..<7) == NSRange(location: 1, length: 3))
        #expect(o.utf16Range(forBytes: 2..<5) == nil && o.nsRange(forBytes: 0..<6) == nil)
        #expect(o.byteRange(forUTF16: 2..<3) == nil)
    }

    @Test func case21_clampedRangesSnapOutwardAndNeverFail() {
        let o = TextOffsets("a😀é")
        #expect(o.clampedUTF16Range(forBytes: 2..<3) == 1..<3, "inside the emoji: start back, end forward")
        #expect(o.clampedUTF16Range(forBytes: 1..<5) == 1..<3, "already on boundaries")
        #expect(o.clampedUTF16Range(forBytes: -10..<100) == 0..<4, "clamped to the text")
        #expect(o.clampedUTF16Range(forBytes: 50..<60) == 4..<4)
        #expect(o.clampedUTF16Range(forBytes: 6..<6) == 3..<4, "empty inside é widens to the character")
    }

    @Test func case22_aLongLineOfWideCharactersIsStillExact() {
        let text = String(repeating: "日😀é", count: 5000)
        let o = TextOffsets(text)
        #expect(o.byteCount == 5000 * (3 + 4 + 2) && o.utf16Count == 5000 * 4)
        #expect(o.utf16Offset(forByte: o.byteCount) == o.utf16Count)
        #expect(o.lineColumn(forByte: o.byteCount) == LineColumn(line: 1, utf16Column: 20001, scalarColumn: 15001))
    }

    // MARK: Against a plain walk, on generated text

    @Test func generatedTextAgreesWithAPlainWalkEverywhere() {
        let pieces = ["a", "b", " ", "é", "日", "😀", "👨\u{200D}👩", "e\u{301}", "\n", "\r\n", "\r", "\u{2028}", "\u{85}", "\u{0B}", "\u{0C}", "#", "€", "🇮🇹"]
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33)
        }
        for _ in 0..<300 {
            var text = ""
            for _ in 0..<(next() % 40) { text += pieces[next() % pieces.count] }
            let o = TextOffsets(text)

            // Bytes and UTF-16.
            let boundaries = reference(text)
            let byBoundary = Dictionary(uniqueKeysWithValues: boundaries.map { ($0.byte, $0.utf16) })
            let byUnit = Dictionary(uniqueKeysWithValues: boundaries.map { ($0.utf16, $0.byte) })
            #expect((o.byteCount, o.utf16Count) == (boundaries.last!.byte, boundaries.last!.utf16))
            for byte in -1...(o.byteCount + 1) {
                #expect(o.utf16Offset(forByte: byte) == byBoundary[byte], "byte \(byte) of \(text.debugDescription)")
            }
            for unit in -1...(o.utf16Count + 1) {
                #expect(o.byteOffset(forUTF16: unit) == byUnit[unit], "unit \(unit) of \(text.debugDescription)")
            }

            // Lines and columns.
            let lines = referenceLines(text)
            #expect(o.lineCount == lines.last!.line, "\(text.debugDescription)")
            for entry in lines {
                guard let position = o.lineColumn(forByte: entry.byte) else { Issue.record("no position at \(entry.byte)"); continue }
                #expect((position.line, position.scalarColumn, position.utf16Column) == (entry.line, entry.scalarColumn, entry.utf16Column),
                        "byte \(entry.byte) of \(text.debugDescription)")
            }
        }
    }

    // MARK: With what the core really reports

    @Test func diagnosticsAndSpansFromTheCoreSelectTheRightTextInAnNSString() throws {
        let source = "// è😀 café 日本\n#let a = 1 + \"x\" // 😀\n*é😀* #let b = 2\n"
        let offsets = TextOffsets(source)
        let ns = source as NSString

        let project = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-typstcore-offsets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        let world = try TypstEngine().makeWorld(root: project, main: "main.typ")
        try world.setOverlay(path: "main.typ", text: source)

        let diagnostic = try #require(try world.compile(generation: 1).diagnostics.first)
        let location = try #require(diagnostic.location)
        let range = try #require(offsets.nsRange(forBytes: location.start..<location.end))
        #expect(ns.substring(with: range) == "1 + \"x\"")
        #expect(location.utf16Range(in: offsets) == range.location..<(range.location + range.length))
        #expect(location.lineColumn(in: offsets)?.line == 2)

        let spans = try TypstSyntax.highlight(source)
        #expect(!spans.isEmpty)
        let bytes = Array(source.utf8)
        for span in spans {
            let units = span.utf16Range(in: offsets)
            let expected = String(decoding: bytes[span.start..<span.end], as: UTF8.self)
            #expect(ns.substring(with: NSRange(location: units.lowerBound, length: units.count)) == expected)
        }
    }

    // MARK: Cost

    @Test func aLargeMixedFileBuildsAndConvertsQuickly() {
        let paragraph = "Ünïcode 日本語 😀 emoji, plain words and numbers 12345.\r\nSecond line with é and 🇮🇹.\n"
        let text = String(repeating: paragraph, count: 20_000)   // about 2 MB
        let start = ContinuousClock.now
        let o = TextOffsets(text)
        var checked = 0
        var byte = 0
        while byte < o.byteCount {
            if let unit = o.utf16Offset(forByte: byte) {
                #expect(o.byteOffset(forUTF16: unit) == byte)
                checked += 1
            }
            byte += 7
        }
        let elapsed = ContinuousClock.now - start
        #expect(checked > 100_000)
        #expect(elapsed < .seconds(10), "took \(elapsed): the conversion should not depend on the file's size")
    }
}
