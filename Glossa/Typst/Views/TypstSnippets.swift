//
//  TypstSnippets.swift
//  Glossa
//
//  The catalog of snippets the Insert bar and the completion popup offer: Typst fragments ready to compile, as
//  text with placeholders (`${name}` is `name`, selected so that typing replaces it; `${}` is empty). Pure
//  values: nothing here touches a view. Tables and headings are made by a function because their size is the
//  reader's choice; the rest are fixed. `trigger` is what typing offers the snippet for in the completion popup.
//

import Foundation

struct TypstSnippet: Equatable, Identifiable {
    enum Category: String, CaseIterable {
        case structure, content, math, code
    }

    /// Stable name, for menus and tests.
    let id: String
    let title: String
    let detail: String
    let category: Category
    /// The short text that offers it while typing (`tab`, `fig`).
    let trigger: String
    /// The snippet with its placeholders, before they are written out.
    let template: String
    /// Whether it stands on lines of its own (a heading, a table) or sits in the running text (a link, a formula).
    var placement: Placement = .inline
    /// The placeholder that takes the text selected when it is inserted (a heading's title, a link's text);
    /// nil for a snippet that does not wrap a selection.
    var selectionPlaceholder: Int?

    enum Placement: Equatable {
        case inline, block
    }

    /// The text to insert and where its placeholders are (UTF-16 units, in order).
    var expanded: (text: String, placeholders: [NSRange]) { TypstCompletionModel.expandAll(template) }
}

enum TypstSnippets {
    /// What a table's size may be: more cells than that is not typed by hand.
    static let tableLimits = 1...20
    static let headingLevels = 1...6

    /// The default place of a picture before the reader chooses one.
    static let defaultImagePath = "assets/image.png"

    // MARK: Made to size

    /// A table of `columns` columns and `rows` rows of content, with a header row above them when `header`.
    static func table(rows: Int, columns: Int, header: Bool = true) -> TypstSnippet {
        let rows = clamp(rows, to: tableLimits)
        let columns = clamp(columns, to: tableLimits)
        func line(_ cell: (Int) -> String) -> String {
            "    " + (1...columns).map { "[\(cell($0))]" }.joined(separator: ", ") + ","
        }
        // A figure, so the table is numbered and has a caption to write (or to take out with the figure).
        var lines = ["#figure(", "  table(", "    columns: \(columns),"]
        if header { lines.append("    table.header(" + (1...columns).map { "[${Header \($0)}]" }.joined(separator: ", ") + "),") }
        for _ in 1...rows { lines.append(line { _ in "${}" }) }
        lines += ["  ),", "  caption: [${Caption}],", ")"]
        return TypstSnippet(id: "table", title: "Table", detail: "A table of \(rows) × \(columns)\(header ? " with a header row" : "") and a caption.",
                            category: .content, trigger: "tab", template: lines.joined(separator: "\n"), placement: .block)
    }

    /// A heading of `level` (1 is the largest).
    static func heading(level: Int) -> TypstSnippet {
        let level = clamp(level, to: headingLevels)
        return TypstSnippet(id: "heading\(level)", title: "Heading \(level)", detail: "A level \(level) heading, numbered.",
                            category: .structure, trigger: "h\(level)",
                            template: "#heading(level: \(level), numbering: \"1.\")[${Title}]",
                            placement: .block, selectionPlaceholder: 0)
    }

    /// A picture at `path` (relative to the file), or at the default place.
    static func image(path: String? = nil) -> TypstSnippet {
        TypstSnippet(id: "image", title: "Image", detail: "A picture from a file, centered on the page.",
                     category: .content, trigger: "img",
                     template: centeredImage(quoted(path)), placement: .block)
    }

    /// A picture centered on the page, at half the width: a block the reader can move or resize.
    private static func centeredImage(_ path: String) -> String {
        "#align(center)[\n  #image(\"\(path)\", width: ${50%})\n]"
    }

    /// Several pictures, one `#image` on a line of its own each.
    static func images(paths: [String]) -> TypstSnippet {
        TypstSnippet(id: "images", title: "Images", detail: "Several pictures, one after the other.",
                     category: .content, trigger: "",
                     template: paths.map { centeredImage(quoted($0)) }.joined(separator: "\n\n"),
                     placement: .block)
    }

    /// A numbered figure with a caption and a label to refer to it, around a picture at `path`.
    static func figure(path: String? = nil) -> TypstSnippet {
        TypstSnippet(id: "figure", title: "Figure", detail: "A picture with a caption and a label to refer to it.",
                     category: .content, trigger: "fig",
                     template: "#figure(\n  image(\"\(quoted(path))\", width: ${80%}),\n  caption: [${Caption}],\n) <${fig-label}>",
                     placement: .block)
    }

    // MARK: Fixed

    static let fixed: [TypstSnippet] = [
        TypstSnippet(id: "bold", title: "Bold", detail: "Strong text.",
                     category: .content, trigger: "bold", template: "*${text}*", selectionPlaceholder: 0),
        TypstSnippet(id: "italic", title: "Italic", detail: "Emphasized text.",
                     category: .content, trigger: "it", template: "_${text}_", selectionPlaceholder: 0),
        TypstSnippet(id: "bullets", title: "Bulleted list", detail: "A list with a bullet for each item.",
                     category: .structure, trigger: "ul", template: "- ${Item}\n- ${Item}\n- ${Item}",
                     placement: .block, selectionPlaceholder: 0),
        TypstSnippet(id: "numbered", title: "Numbered list", detail: "A list numbered automatically.",
                     category: .structure, trigger: "ol", template: "+ ${Item}\n+ ${Item}\n+ ${Item}",
                     placement: .block, selectionPlaceholder: 0),
        TypstSnippet(id: "equation", title: "Equation", detail: "A formula in the line of text.",
                     category: .math, trigger: "eq", template: "$${x}$", selectionPlaceholder: 0),
        TypstSnippet(id: "equationBlock", title: "Equation block", detail: "A formula on its own line.",
                     category: .math, trigger: "eqb", template: "$ ${x} $",
                     placement: .block, selectionPlaceholder: 0),
        TypstSnippet(id: "codeBlock", title: "Code block", detail: "Raw text in a monospaced block, with its language.",
                     category: .code, trigger: "code", template: "```${text}\n${code}\n```",
                     placement: .block, selectionPlaceholder: 1),
        TypstSnippet(id: "link", title: "Link", detail: "A link to a web address.",
                     category: .content, trigger: "link", template: "#link(\"${https://example.com}\")[${text}]",
                     selectionPlaceholder: 1),
        TypstSnippet(id: "footnote", title: "Footnote", detail: "A note at the foot of the page.",
                     category: .content, trigger: "fn", template: "#footnote[${Note}]", selectionPlaceholder: 0),
        TypstSnippet(id: "reference", title: "Reference", detail: "A reference to a label of the document.",
                     category: .content, trigger: "ref", template: "@${label}"),
        TypstSnippet(id: "pageBreak", title: "Page break", detail: "Starts a new page.",
                     category: .structure, trigger: "pb", template: "#pagebreak()", placement: .block),
    ]

    /// Every snippet with its usual shape (a 3 × 2 table, a level 1–3 heading), in the order a menu shows them.
    static let all: [TypstSnippet] =
        [heading(level: 1), heading(level: 2), heading(level: 3), table(rows: 2, columns: 3), image(), figure()] + fixed

    // MARK: Looking up

    /// The snippet of the catalog with `id`.
    static func snippet(withID id: String) -> TypstSnippet? { all.first { $0.id == id } }

    /// The snippet that `trigger` names exactly, ignoring case.
    static func snippet(forTrigger trigger: String) -> TypstSnippet? {
        let needle = trigger.lowercased()
        return all.first { $0.trigger == needle }
    }

    /// The snippets typing `typed` offers: those whose trigger begins with it, shortest trigger first, then in menu order.
    /// Nothing typed offers none: snippets are asked for, never forced on someone writing.
    static func matching(_ typed: String) -> [TypstSnippet] {
        let needle = typed.lowercased()
        guard !needle.isEmpty else { return [] }
        return all.enumerated()
            .filter { $0.element.trigger.hasPrefix(needle) }
            .sorted { ($0.element.trigger.count, $0.offset) < ($1.element.trigger.count, $1.offset) }
            .map(\.element)
    }

    // MARK: Helpers

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int { min(max(value, range.lowerBound), range.upperBound) }

    /// A path as it goes between the quotes of a Typst string: backslashes and quotes escaped, and a `${` written
    /// as `\u{24}{` (the same text to Typst) so that it is not read as a placeholder.
    private static func quoted(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "${\(defaultImagePath)}" }
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return escaped.replacingOccurrences(of: "${", with: "\\u{24}{")
    }
}
