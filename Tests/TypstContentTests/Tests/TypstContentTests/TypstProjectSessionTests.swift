import Foundation
import XCTest
@testable import TypstContent

/// What a project tab keeps between launches, and what comes back of it when the folder changed meanwhile.
@MainActor
final class TypstProjectSessionTests: XCTestCase {
    private func snapshot(open: [String] = ["a.typ", "b.typ"], active: String = "b.typ",
                          cursors: [String: Int] = ["a.typ": 3, "b.typ": 9]) -> TypstProjectSession.Snapshot {
        .init(openFiles: open, activeFile: active, cursors: cursors, layout: "split", sourceFraction: 0.4,
              explorerWidth: 260, explorerIsVisible: false)
    }

    // MARK: Writing

    func testWriteKeepsFilesLayoutAndExplorer() {
        var record = TypstWorkspaceRecord()
        TypstProjectSession.write(snapshot(), into: &record)
        XCTAssertEqual(record.openFiles, ["a.typ", "b.typ"])
        XCTAssertEqual(record.activeFile, "b.typ")
        XCTAssertEqual(record.files["b.typ"]?.cursorOffset, 9)
        XCTAssertEqual(record.layout, "split")
        XCTAssertEqual(record.sourceFraction, 0.4)
        XCTAssertEqual(record.explorerWidth, 260)
        XCTAssertEqual(record.explorerIsVisible, false)
    }

    func testWriteKeepsWhatAClosedFileHeld() {
        var record = TypstWorkspaceRecord(files: ["old.typ": .init(cursorOffset: 5, previewPage: 2)])
        TypstProjectSession.write(snapshot(), into: &record)
        XCTAssertEqual(record.files["old.typ"]?.cursorOffset, 5)
        XCTAssertEqual(record.files["old.typ"]?.previewPage, 2)
    }

    func testWriteKeepsThePreviewPlaceOfAnOpenFile() {
        var record = TypstWorkspaceRecord(files: ["a.typ": .init(cursorOffset: 1, previewPage: 4)])
        TypstProjectSession.write(snapshot(), into: &record)
        XCTAssertEqual(record.files["a.typ"]?.cursorOffset, 3)
        XCTAssertEqual(record.files["a.typ"]?.previewPage, 4)
    }

    // MARK: Reading

    func testPlanReturnsFilesInOrderWithTheirCursors() {
        var record = TypstWorkspaceRecord()
        TypstProjectSession.write(snapshot(), into: &record)
        let plan = TypstProjectSession.plan(from: record, main: "main.typ", isOpenable: { _ in true })
        XCTAssertEqual(plan.files, ["a.typ", "b.typ"])
        XCTAssertEqual(plan.active, "b.typ")
        XCTAssertEqual(plan.cursors, ["a.typ": 3, "b.typ": 9])
        XCTAssertEqual(plan.layout, "split")
        XCTAssertEqual(plan.sourceFraction, 0.4)
        XCTAssertEqual(plan.explorerWidth, 260)
        XCTAssertEqual(plan.explorerIsVisible, false)
    }

    func testPlanDropsAFileThatIsGone() {
        var record = TypstWorkspaceRecord()
        TypstProjectSession.write(snapshot(), into: &record)
        let plan = TypstProjectSession.plan(from: record, main: "main.typ", isOpenable: { $0 != "a.typ" })
        XCTAssertEqual(plan.files, ["b.typ"])
        XCTAssertNil(plan.cursors["a.typ"])
    }

    func testPlanFallsBackToTheMainFileWhenTheActiveOneIsGone() {
        var record = TypstWorkspaceRecord()
        TypstProjectSession.write(snapshot(), into: &record)
        let plan = TypstProjectSession.plan(from: record, main: "main.typ", isOpenable: { $0 != "b.typ" })
        XCTAssertEqual(plan.files, ["a.typ"])
        XCTAssertNil(plan.active)
    }

    func testPlanNeverListsTheMainFileOrARepeat() {
        let record = TypstWorkspaceRecord(openFiles: ["main.typ", "a.typ", "a.typ"], activeFile: "main.typ")
        let plan = TypstProjectSession.plan(from: record, main: "main.typ", isOpenable: { _ in true })
        XCTAssertEqual(plan.files, ["a.typ"])
        XCTAssertNil(plan.active)
    }

    func testPlanIgnoresNegativeCursorsAndNonFiniteNumbers() {
        let record = TypstWorkspaceRecord(openFiles: ["a.typ"], files: ["a.typ": .init(cursorOffset: -4)],
                                          sourceFraction: .nan, explorerWidth: .infinity)
        let plan = TypstProjectSession.plan(from: record, main: "main.typ", isOpenable: { _ in true })
        XCTAssertTrue(plan.cursors.isEmpty)
        XCTAssertNil(plan.sourceFraction)
        XCTAssertNil(plan.explorerWidth)
    }

    func testAnEmptyRecordAsksForNothing() {
        XCTAssertEqual(TypstProjectSession.plan(from: TypstWorkspaceRecord(), main: "main.typ", isOpenable: { _ in true }), .init())
    }

    // MARK: A real project

    private func makeProject() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        try "main".write(to: root.appendingPathComponent("main.typ"), atomically: true, encoding: .utf8)
        try "chapter a".write(to: root.appendingPathComponent("chapters/a.typ"), atomically: true, encoding: .utf8)
        try "chapter b".write(to: root.appendingPathComponent("b.typ"), atomically: true, encoding: .utf8)
        return root
    }

    func testTheOpenFilesOfARealProjectAreCapturedAndReopened() throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = TypstProjectFiles(root: root, main: "main.typ", mainBuffer: try TypstBuffer(contentsOf: root.appendingPathComponent("main.typ")))
        _ = files.open("chapters/a.typ")
        _ = files.open("b.typ")
        files.buffer(for: "chapters/a.typ")?.cursorOffset = 4
        files.activate("chapters/a.typ")
        let state = files.sessionState
        XCTAssertEqual(state.openFiles, ["chapters/a.typ", "b.typ"])
        XCTAssertEqual(state.active, "chapters/a.typ")
        XCTAssertEqual(state.cursors["chapters/a.typ"], 4)
        XCTAssertNil(state.cursors["main.typ"])

        var record = TypstWorkspaceRecord()
        TypstProjectSession.write(.init(openFiles: state.openFiles, activeFile: state.active, cursors: state.cursors,
                                        layout: "split", sourceFraction: 0.5, explorerWidth: 220, explorerIsVisible: true),
                                  into: &record)
        try FileManager.default.removeItem(at: root.appendingPathComponent("b.typ"))
        let again = TypstProjectFiles(root: root, main: "main.typ", mainBuffer: try TypstBuffer(contentsOf: root.appendingPathComponent("main.typ")))
        let plan = TypstProjectSession.plan(from: record, main: "main.typ", isOpenable: { again.isOpenable($0) })
        XCTAssertEqual(plan.files, ["chapters/a.typ"])
        XCTAssertEqual(plan.active, "chapters/a.typ")
        XCTAssertEqual(plan.cursors["chapters/a.typ"], 4)
    }
}
