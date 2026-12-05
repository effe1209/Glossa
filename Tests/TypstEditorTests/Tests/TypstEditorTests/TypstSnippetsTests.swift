import Foundation
import TypstCore
import XCTest
@testable import TypstEditor

/// T4b.1: the snippet catalog, as text and as Typst.
final class TypstSnippetsTests: XCTestCase {
    private let allShapes: [TypstSnippet] =
        TypstSnippets.all + [TypstSnippets.table(rows: 1, columns: 1, header: false), TypstSnippets.table(rows: 4, columns: 5),
                             TypstSnippets.table(rows: 3, columns: 2, header: false), TypstSnippets.heading(level: 4),
                             TypstSnippets.heading(level: 6), TypstSnippets.image(path: "pictures/a b.png"),
                             TypstSnippets.figure(path: "assets/x.png")]

    // MARK: As text

    func testIdsAndTriggersAreUniqueAndEverythingIsDescribed() {
        XCTAssertEqual(Set(TypstSnippets.all.map(\.id)).count, TypstSnippets.all.count)
        XCTAssertEqual(Set(TypstSnippets.all.map(\.trigger)).count, TypstSnippets.all.count)
        for snippet in TypstSnippets.all {
            XCTAssertFalse(snippet.title.isEmpty, snippet.id)
            XCTAssertTrue(snippet.detail.hasSuffix("."), snippet.id)
            XCTAssertTrue(snippet.trigger.allSatisfy { $0.isLowercase || $0.isNumber }, snippet.trigger)
        }
        XCTAssertEqual(Set(TypstSnippets.all.map(\.category)), Set(TypstSnippet.Category.allCases), "every category is used")
    }

    func testEveryTemplateWritesOutCleanly() {
        for snippet in allShapes {
            let (text, placeholders) = snippet.expanded
            XCTAssertFalse(text.contains("${"), "\(snippet.id) has an unclosed or unwritten marker: \(text)")
            XCTAssertFalse(text.isEmpty)
            let length = (text as NSString).length
            var end = 0
            for range in placeholders {
                XCTAssertGreaterThanOrEqual(range.location, end, "\(snippet.id): placeholders are in order and apart")
                XCTAssertLessThanOrEqual(NSMaxRange(range), length)
                end = NSMaxRange(range)
            }
        }
    }

    func testTheFixedSnippetsAreWrittenAsDocumented() {
        let texts = Dictionary(uniqueKeysWithValues: TypstSnippets.fixed.map { ($0.id, $0.expanded.text) })
        XCTAssertEqual(texts["bullets"], "- Item\n- Item\n- Item")
        XCTAssertEqual(texts["numbered"], "+ Item\n+ Item\n+ Item")
        XCTAssertEqual(texts["equation"], "$x$")
        XCTAssertEqual(texts["equationBlock"], "$ x $")
        XCTAssertEqual(texts["codeBlock"], "```text\ncode\n```")
        XCTAssertEqual(texts["link"], "#link(\"https://example.com\")[text]")
        XCTAssertEqual(texts["footnote"], "#footnote[Note]")
        XCTAssertEqual(texts["reference"], "@label")
        XCTAssertEqual(texts["pageBreak"], "#pagebreak()")
        XCTAssertEqual(TypstSnippets.figure().expanded.text,
                       "#figure(\n  image(\"assets/image.png\", width: 80%),\n  caption: [Caption],\n) <fig-label>")
    }

    func testTheTableHasTheChosenShape() {
        let table = TypstSnippets.table(rows: 3, columns: 2)
        let text = table.expanded.text
        XCTAssertTrue(text.hasPrefix("#figure(\n  table(\n    columns: 2,"))
        XCTAssertEqual(text.components(separatedBy: "\n").filter { $0.hasPrefix("    [") }.count, 3, "rows of content")
        XCTAssertEqual(text.components(separatedBy: "table.header(").count - 1, 1)
        XCTAssertTrue(text.contains("[Header 1], [Header 2]"))
        let bare = TypstSnippets.table(rows: 1, columns: 3, header: false).expanded.text
        XCTAssertFalse(bare.contains("table.header"))
        XCTAssertEqual(bare.components(separatedBy: "[").count - 1, 4, "three cells and the caption")
        XCTAssertEqual(table.expanded.placeholders.count, 2 + 3 * 2 + 1, "header names, every empty cell and the caption, in reading order")
        XCTAssertEqual(table.expanded.placeholders.first.map { (text as NSString).substring(with: $0) }, "Header 1")
    }

    func testSizesAreClamped() {
        XCTAssertEqual(TypstSnippets.table(rows: 0, columns: -3).expanded.text.components(separatedBy: "columns: 1").count, 2)
        XCTAssertTrue(TypstSnippets.table(rows: 99, columns: 99).expanded.text.contains("columns: 20,"))
        XCTAssertEqual(TypstSnippets.heading(level: 0).expanded.text, "#heading(level: 1, numbering: \"1.\")[Title]")
        XCTAssertEqual(TypstSnippets.heading(level: 9).expanded.text, "#heading(level: 6, numbering: \"1.\")[Title]")
        XCTAssertEqual(TypstSnippets.heading(level: 3).trigger, "h3")
    }

    func testThePlaceholderOfAHeadingIsItsTitle() {
        let (text, placeholders) = TypstSnippets.heading(level: 2).expanded
        XCTAssertEqual(text, "#heading(level: 2, numbering: \"1.\")[Title]")
        XCTAssertEqual(placeholders, [NSRange(location: 36, length: 5)])
    }

    func testAnImagePathIsEscapedAndLeftUnreadAsAPlaceholder() {
        XCTAssertEqual(TypstSnippets.image(path: "a\"b\\c.png").expanded.text, "#align(center)[\n  #image(\"a\\\"b\\\\c.png\", width: 50%)\n]")
        let tricky = TypstSnippets.image(path: "dir/${x}.png").expanded
        XCTAssertEqual(tricky.text, "#align(center)[\n  #image(\"dir/\\u{24}{x}.png\", width: 50%)\n]")
        XCTAssertEqual(tricky.placeholders.count, 1, "only the width is a placeholder")
        let defaulted = TypstSnippets.image().expanded
        XCTAssertEqual(defaulted.placeholders.first.map { (defaulted.text as NSString).substring(with: $0) }, "assets/image.png",
                       "the default path is selected so that typing replaces it")
        XCTAssertEqual(TypstSnippets.image(path: "").expanded.text, defaulted.text)
    }

    // MARK: Looking up

    func testALookupByTriggerIgnoresCase() {
        XCTAssertEqual(TypstSnippets.snippet(forTrigger: "FIG")?.id, "figure")
        XCTAssertNil(TypstSnippets.snippet(forTrigger: "fi"))
    }

    func testTypingOffersSnippetsByTriggerPrefixShortestFirst() {
        XCTAssertEqual(TypstSnippets.matching("e").map(\.trigger), ["eq", "eqb"])
        XCTAssertEqual(TypstSnippets.matching("EQ").map(\.trigger), ["eq", "eqb"])
        XCTAssertEqual(TypstSnippets.matching("h").map(\.trigger), ["h1", "h2", "h3"])
        XCTAssertEqual(TypstSnippets.matching("fig").map(\.id), ["figure"])
        XCTAssertEqual(TypstSnippets.matching("f").map(\.trigger), ["fn", "fig"], "a shorter trigger comes before one earlier in the menu")
        XCTAssertTrue(TypstSnippets.matching("").isEmpty)
        XCTAssertTrue(TypstSnippets.matching("zzz").isEmpty)
    }

    // MARK: As Typst

    private static let engine = try! TypstEngine()

    /// 1 × 1 PNG: enough for the compiler to accept `#image`.
    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    /// Compiles `body` after a small page setup, in a folder holding the pictures the snippets point at.
    private func diagnostics(of body: String) throws -> [TypstDiagnostic] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-snippets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("pictures"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["assets/image.png", "assets/x.png", "pictures/a b.png"] {
            try Self.png.write(to: root.appendingPathComponent(path))
        }
        let world = try Self.engine.makeWorld(root: root, main: "main.typ")
        try world.setOverlay(path: "main.typ", text: "#set page(width: 10cm, height: auto)\n\(body)\n\n#figure([target], caption: [Target]) <label>\n")
        return try world.compile(generation: 1).diagnostics
    }

    func testEverySnippetCompilesWithoutErrors() throws {
        for snippet in allShapes {
            let errors = try diagnostics(of: snippet.expanded.text).filter { $0.severity == .error }
            XCTAssertTrue(errors.isEmpty, "\(snippet.id): \(errors.map(\.message)) in\n\(snippet.expanded.text)")
        }
    }

    func testASnippetWithItsPlaceholdersFilledStillCompilesAndShowsWhatWasTyped() throws {
        let table = TypstSnippets.table(rows: 2, columns: 2)
        var (text, placeholders) = table.expanded
        // Fill from the last placeholder back so the earlier ranges stay valid.
        for (index, range) in placeholders.enumerated().reversed() {
            text = (text as NSString).replacingCharacters(in: range, with: "v\(index)")
        }
        XCTAssertTrue(text.contains("[v0], [v1]"))
        XCTAssertTrue(try diagnostics(of: text).filter { $0.severity == .error }.isEmpty)
    }

    func testAMistypedSnippetWouldBeCaught() throws {
        // The compile check has teeth: a table whose column count disagrees with its cells is an error.
        let errors = try diagnostics(of: "#table(columns: 2, [a], [b], [c], [d], oops)").filter { $0.severity == .error }
        XCTAssertFalse(errors.isEmpty)
    }
}
