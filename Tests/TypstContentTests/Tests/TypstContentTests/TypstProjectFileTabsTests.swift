import XCTest
@testable import TypstContent

@MainActor
final class TypstProjectFileTabsTests: XCTestCase {
    private func project(_ names: [String]) throws -> (TypstProjectFiles, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["main.typ"] + names { try name.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let files = TypstProjectFiles(root: root, main: "main.typ", mainBuffer: try TypstBuffer(contentsOf: root.appendingPathComponent("main.typ")))
        for name in names { _ = files.open(name) }
        return (files, root)
    }

    func testTabsMoveButTheMainFileStaysFirst() throws {
        let (files, root) = try project(["a.typ", "b.typ", "c.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(files.move("c.typ", to: 1))
        XCTAssertEqual(files.order, ["main.typ", "c.typ", "a.typ", "b.typ"])
        XCTAssertTrue(files.move("c.typ", to: 3))
        XCTAssertEqual(files.order, ["main.typ", "a.typ", "b.typ", "c.typ"])
        XCTAssertTrue(files.move("b.typ", to: 0), "nothing goes before the main file")
        XCTAssertEqual(files.order, ["main.typ", "b.typ", "a.typ", "c.typ"])
        XCTAssertTrue(files.move("b.typ", to: 99), "past the end is the end")
        XCTAssertEqual(files.order, ["main.typ", "a.typ", "c.typ", "b.typ"])
    }

    func testMovingNothingChangesNothing() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertFalse(files.move("main.typ", to: 2), "the main file does not move")
        XCTAssertFalse(files.move("zzz.typ", to: 1), "a file that is not open")
        XCTAssertFalse(files.move("a.typ", to: 1), "already there")
        XCTAssertEqual(files.order, ["main.typ", "a.typ", "b.typ"])
    }

    func testNextAndPreviousGoRoundTheEnds() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("main.typ")
        XCTAssertEqual(files.neighbor(by: 1), "a.typ")
        XCTAssertEqual(files.neighbor(by: -1), "b.typ", "before the first is the last")
        files.activate("b.typ")
        XCTAssertEqual(files.neighbor(by: 1), "main.typ", "after the last is the first")
        XCTAssertEqual(files.neighbor(by: -1), "a.typ")
        XCTAssertEqual(files.neighbor(by: 3), "b.typ", "a full turn")
        XCTAssertEqual(files.neighbor(by: -4), "a.typ")
    }

    func testTheOrderOfTheTabsIsWhatTheSessionKeeps() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.move("b.typ", to: 1)
        XCTAssertEqual(files.sessionState.openFiles, ["b.typ", "a.typ"])
    }

    func testTabTitlesAreNamesUntilTwoShareOne() {
        XCTAssertEqual(TypstProjectFiles.tabTitles(for: ["main.typ", "chapters/a.typ", "b.typ"]), ["main.typ", "a.typ", "b.typ"])
        XCTAssertEqual(TypstProjectFiles.tabTitles(for: ["main.typ", "chapters/intro.typ", "appendix/intro.typ"]),
                       ["main.typ", "intro.typ · chapters", "intro.typ · appendix"])
        XCTAssertEqual(TypstProjectFiles.tabTitles(for: ["intro.typ", "chapters/intro.typ"]), ["intro.typ", "intro.typ · chapters"],
                       "a file at the root has no folder to add")
    }

    // MARK: Split

    func testSplittingPutsAnotherOpenFileInTheSecondColumn() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("main.typ")
        XCTAssertNil(files.secondary)
        XCTAssertTrue(files.splitEditor())
        XCTAssertEqual(files.secondary, "a.typ", "the file after the one being edited")
        XCTAssertTrue(files.openToSide("b.typ"))
        XCTAssertEqual(files.secondary, "b.typ")
        files.closeSplit()
        XCTAssertNil(files.secondary)
    }

    func testTheActiveFileOpenedToTheSideGivesItsNeighbour() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("a.typ")
        XCTAssertTrue(files.openToSide("a.typ"))
        XCTAssertEqual(files.secondary, "b.typ", "never the same file in both columns")
    }

    func testThereIsNothingToSplitWithOneFileOrAFileThatIsNotOpen() throws {
        let (files, root) = try project([])
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertFalse(files.splitEditor())
        XCTAssertFalse(files.openToSide("zzz.typ"))
        XCTAssertNil(files.secondary)
    }

    func testBringingTheSecondFileToTheFirstColumnSwapsThem() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("main.typ")
        files.openToSide("a.typ")
        files.activate("a.typ")
        XCTAssertEqual(files.active, "a.typ")
        XCTAssertEqual(files.primary, "a.typ")
        XCTAssertEqual(files.secondary, "main.typ")
        files.activate("b.typ")
        XCTAssertEqual(files.secondary, "main.typ", "another file leaves the second column alone")
    }

    func testTheColumnTheReaderClicksIsTheActiveOne() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("main.typ")
        files.openToSide("a.typ")
        XCTAssertEqual(files.active, "main.typ", "splitting leaves the first column active")
        files.focus(second: true)
        XCTAssertEqual(files.active, "a.typ")
        XCTAssertEqual(files.primary, "main.typ")
        files.focus(second: false)
        XCTAssertEqual(files.active, "main.typ")
    }

    func testTabsAndNeighboursActOnTheActiveColumn() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("main.typ")
        files.openToSide("a.typ")
        files.focus(second: true)
        XCTAssertEqual(files.neighbor(by: 1), "b.typ", "counted from the file in the second column")
        files.activate("b.typ")
        XCTAssertEqual(files.secondary, "b.typ")
        XCTAssertEqual(files.primary, "main.typ", "the first column keeps its file")
        files.activate("main.typ")
        XCTAssertEqual(files.secondary, "main.typ")
        XCTAssertEqual(files.primary, "b.typ", "a file from the other column: they change places")
    }

    func testTheSecondColumnCannotBeActiveWithoutOne() throws {
        let (files, root) = try project(["a.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.focus(second: true)
        XCTAssertFalse(files.focusesSecondary)
        XCTAssertEqual(files.active, "main.typ")
    }

    func testClosingTheSplitKeepsTheFileTheReaderWasIn() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("main.typ")
        files.openToSide("a.typ")
        files.focus(second: true)
        files.closeSplit()
        XCTAssertNil(files.secondary)
        XCTAssertFalse(files.focusesSecondary)
        XCTAssertEqual(files.active, "a.typ")
        XCTAssertEqual(files.primary, "a.typ")
    }

    func testClosingTheActiveSecondFileGoesBackToTheFirstColumn() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("main.typ")
        files.openToSide("a.typ")
        files.focus(second: true)
        XCTAssertTrue(files.close("a.typ"))
        XCTAssertEqual(files.active, "main.typ")
        XCTAssertFalse(files.focusesSecondary)
    }

    func testClosingTheSecondFileEndsTheSplitAndSoDoesLeavingOneFile() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("main.typ")
        files.openToSide("a.typ")
        XCTAssertTrue(files.close("a.typ"))
        XCTAssertNil(files.secondary)
        files.openToSide("b.typ")
        files.discard("b.typ")
        XCTAssertNil(files.secondary)
        XCTAssertFalse(files.splitEditor(), "one file again")
    }

    func testClosingTheFileBeingEditedNeverLeavesTheSameFileInBothColumns() throws {
        let (files, root) = try project(["a.typ", "b.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        files.activate("b.typ")
        files.openToSide("a.typ")
        XCTAssertTrue(files.close("b.typ"))
        XCTAssertEqual(files.active, "a.typ", "the file before it takes over")
        XCTAssertNil(files.secondary)
    }
}
