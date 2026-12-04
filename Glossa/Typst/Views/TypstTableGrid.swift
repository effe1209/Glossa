//
//  TypstTableGrid.swift
//  Glossa
//
//  The size choice of the Insert bar's table, as plain values: a grid of cells the pointer sweeps over (the
//  cells from the corner to the one under it are lit) and two steppers for sizes beyond the grid, both
//  moving the same pair of numbers. Rows count the rows of content; a header row, when asked for, is
//  one more above them.
//

import Foundation

struct TypstTableGrid: Equatable {
    /// How many cells the grid shows each way. Larger tables are chosen with the steppers.
    static let shownColumns = 8
    static let shownRows = 6

    private(set) var columns = 3
    private(set) var rows = 2
    var includesHeader = true

    init(columns: Int = 3, rows: Int = 2, includesHeader: Bool = true) {
        self.includesHeader = includesHeader
        self.columns = Self.clamped(columns)
        self.rows = Self.clamped(rows)
    }

    private static func clamped(_ value: Int) -> Int {
        min(max(value, TypstSnippets.tableLimits.lowerBound), TypstSnippets.tableLimits.upperBound)
    }

    // MARK: Choosing

    /// The pointer is over the cell at `column` and `row` (both from 1): the table is that big.
    mutating func hover(column: Int, row: Int) {
        columns = min(Self.clamped(column), Self.shownColumns)
        rows = min(Self.clamped(row), Self.shownRows)
    }

    mutating func setColumns(_ value: Int) { columns = Self.clamped(value) }
    mutating func setRows(_ value: Int) { rows = Self.clamped(value) }

    /// Whether the cell at `column` and `row` is inside the chosen size, and so lit.
    func isLit(column: Int, row: Int) -> Bool { column <= columns && row <= rows }

    // MARK: Result

    /// What the choice says in words, for the bar and for VoiceOver.
    var label: String {
        "\(columns) \(columns == 1 ? "column" : "columns") × \(rows) \(rows == 1 ? "row" : "rows")" + (includesHeader ? " + header" : "")
    }

    var snippet: TypstSnippet { TypstSnippets.table(rows: rows, columns: columns, header: includesHeader) }
}
