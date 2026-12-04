//
//  TypstInsertBar.swift
//  Glossa
//
//  The Insert bar of the Typst toolbar: a popover from its Insert button with a grid to size a table by
//  sweeping over it, steppers for larger ones, and a button for every other snippet. Choosing one inserts it at
//  the caret of the source (`TypstContent.insertSnippet`) and closes the popover, so the reader is typing in
//  the new text at once.
//

import SwiftUI

@MainActor
struct TypstInsertBar: View {
    let content: TypstContent
    let onDone: () -> Void

    @State private var grid = TypstTableGrid()

    private static let cell: CGFloat = 18
    /// Wide enough for the longest title ("Equation block") beside its icon, two to a row.
    private static let width: CGFloat = 350

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingMD) {
            tableSection
            Divider()
            headings
            snippetButtons
        }
        .padding(DesignTokens.spacingMD)
        .frame(width: Self.width)
    }

    private func insert(_ snippet: TypstSnippet) {
        content.insertSnippet(snippet)
        onDone()
    }

    /// A picture asks for a file first: the popover closes before the panel opens.
    private func choose(_ snippet: TypstSnippet) {
        switch snippet.id {
        case "image": onDone(); content.insertImage(.image)
        case "figure": onDone(); content.insertImage(.figure)
        default: insert(snippet)
        }
    }

    // MARK: Table

    private var tableSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingSM) {
            Text("Table").font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(1...TypstTableGrid.shownRows, id: \.self) { row in
                    HStack(spacing: 3) {
                        ForEach(1...TypstTableGrid.shownColumns, id: \.self) { column in
                            cellView(column: column, row: row)
                        }
                    }
                }
            }
            HStack {
                Text(grid.label).font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                Spacer()
                Toggle("Header", isOn: $grid.includesHeader).toggleStyle(.checkbox)
            }
            HStack(spacing: DesignTokens.spacingMD) {
                Stepper("Columns: \(grid.columns)", value: Binding(get: { grid.columns }, set: { grid.setColumns($0) }),
                        in: TypstSnippets.tableLimits)
                    .monospacedDigit()
                Stepper("Rows: \(grid.rows)", value: Binding(get: { grid.rows }, set: { grid.setRows($0) }),
                        in: TypstSnippets.tableLimits)
                    .monospacedDigit()
            }
            .font(.caption)
        }
    }

    private func cellView(column: Int, row: Int) -> some View {
        let lit = grid.isLit(column: column, row: row)
        return RoundedRectangle(cornerRadius: 3)
            .fill(lit ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.18))
            .frame(width: Self.cell, height: Self.cell)
            .contentShape(Rectangle())
            .onHover { inside in if inside { grid.hover(column: column, row: row) } }
            .onTapGesture {
                grid.hover(column: column, row: row)
                insert(grid.snippet)
            }
            .accessibilityElement()
            .accessibilityLabel("\(column) columns by \(row) rows")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                grid.hover(column: column, row: row)
                insert(grid.snippet)
            }
            .glossaClickCursor()
    }

    // MARK: Headings and the rest

    private var headings: some View {
        HStack(spacing: DesignTokens.spacingSM) {
            Text("Heading").font(.caption).foregroundStyle(.secondary)
            ForEach(1...3, id: \.self) { level in
                Button("H\(level)") { insert(TypstSnippets.heading(level: level)) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Heading \(level)")
            }
        }
    }

    private static let symbols: [String: String] = [
        "image": "photo", "figure": "photo.on.rectangle", "bullets": "list.bullet", "numbered": "list.number",
        "codeBlock": "chevron.left.forwardslash.chevron.right", "equation": "function", "equationBlock": "sum",
        "link": "link", "footnote": "note.text", "reference": "at", "pageBreak": "square.split.1x2",
    ]

    private var snippetButtons: some View {
        let items: [TypstSnippet] = [TypstSnippets.image(), TypstSnippets.figure()] + TypstSnippets.fixed
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: DesignTokens.spacingSM), GridItem(.flexible())],
                         alignment: .leading, spacing: DesignTokens.spacingSM) {
            ForEach(items) { snippet in
                Button { choose(snippet) } label: {
                    Label(snippet.id == "image" || snippet.id == "figure" ? snippet.title + "…" : snippet.title,
                          systemImage: Self.symbols[snippet.id] ?? "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .help(snippet.detail)
            }
        }
    }
}
