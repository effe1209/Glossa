import XCTest
@testable import TypstEditor

/// T4b.4: the table size choice of the Insert bar.
final class TypstTableGridTests: XCTestCase {
    func testItStartsAsAThreeByTwoTableWithAHeader() {
        let grid = TypstTableGrid()
        XCTAssertEqual(grid.columns, 3)
        XCTAssertEqual(grid.rows, 2)
        XCTAssertTrue(grid.includesHeader)
    }

    func testHoveringACellSizesTheTableToIt() {
        var grid = TypstTableGrid()
        grid.hover(column: 5, row: 4)
        XCTAssertEqual(grid.columns, 5)
        XCTAssertEqual(grid.rows, 4)
    }

    func testTheGridCannotChooseMoreThanItShows() {
        var grid = TypstTableGrid()
        grid.hover(column: 40, row: 40)
        XCTAssertEqual(grid.columns, TypstTableGrid.shownColumns)
        XCTAssertEqual(grid.rows, TypstTableGrid.shownRows)
        grid.hover(column: 0, row: -2)
        XCTAssertEqual(grid.columns, 1)
        XCTAssertEqual(grid.rows, 1)
    }

    func testTheSteppersGoBeyondTheGridUpToTheLimit() {
        var grid = TypstTableGrid()
        grid.setColumns(12)
        grid.setRows(15)
        XCTAssertEqual(grid.columns, 12)
        XCTAssertEqual(grid.rows, 15)
        grid.setColumns(99)
        grid.setRows(0)
        XCTAssertEqual(grid.columns, TypstSnippets.tableLimits.upperBound)
        XCTAssertEqual(grid.rows, TypstSnippets.tableLimits.lowerBound)
    }

    func testTheCellsFromTheCornerToTheChoiceAreLit() {
        var grid = TypstTableGrid()
        grid.hover(column: 3, row: 2)
        XCTAssertTrue(grid.isLit(column: 1, row: 1))
        XCTAssertTrue(grid.isLit(column: 3, row: 2))
        XCTAssertFalse(grid.isLit(column: 4, row: 2))
        XCTAssertFalse(grid.isLit(column: 3, row: 3))
        XCTAssertFalse(grid.isLit(column: 8, row: 6))
    }

    func testTheLabelSaysWhatWillBeInserted() {
        var grid = TypstTableGrid()
        XCTAssertEqual(grid.label, "3 columns × 2 rows + header")
        grid.includesHeader = false
        XCTAssertEqual(grid.label, "3 columns × 2 rows")
        grid.hover(column: 1, row: 1)
        XCTAssertEqual(grid.label, "1 column × 1 row")
    }

    func testTheInitialSizeIsClamped() {
        let grid = TypstTableGrid(columns: 100, rows: -1, includesHeader: false)
        XCTAssertEqual(grid.columns, TypstSnippets.tableLimits.upperBound)
        XCTAssertEqual(grid.rows, TypstSnippets.tableLimits.lowerBound)
        XCTAssertFalse(grid.includesHeader)
    }

    func testTheSnippetHasTheChosenShape() {
        var grid = TypstTableGrid()
        grid.hover(column: 4, row: 3)
        let text = grid.snippet.expanded.text
        XCTAssertTrue(text.hasPrefix("#figure(\n  table(\n    columns: 4,"))
        XCTAssertTrue(text.contains("table.header("))
        XCTAssertEqual(text.components(separatedBy: "\n").filter { $0.hasPrefix("    [") }.count, 3)
        grid.includesHeader = false
        XCTAssertFalse(grid.snippet.expanded.text.contains("table.header("))
        grid.setRows(9)
        XCTAssertEqual(grid.snippet.expanded.text.components(separatedBy: "\n").filter { $0.hasPrefix("    [") }.count, 9)
    }
}
