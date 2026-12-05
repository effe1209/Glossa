import Foundation
import XCTest
@testable import TypstWorkspace

/// The plan for the paths of a project when a file moves, and what is written back.
final class TypstReferenceUpdateTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("glossa-upd-\(UUID().uuidString)", isDirectory: true)
        for folder in ["chapters", "img", ".hidden"] { try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
        let files = [
            "main.typ": "#include \"chapters/a.typ\"\n#image(\"img/x.png\")\n",
            "chapters/a.typ": "#image(\"../img/x.png\")\n#include \"b.typ\"\n",
            "chapters/b.typ": "plain\n",
            "img/x.png": "png",
            ".hidden/h.typ": "#include \"../main.typ\"\n",
            "notes.txt": "#image(\"img/x.png\")",
        ]
        for (path, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
    }

    override func tearDown() { try? fm.removeItem(at: root) }

    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(path).path) }
    private func text(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

    func testListsTheTypstFilesOfTheProjectAndNothingElse() {
        XCTAssertEqual(Set(TypstReferenceUpdate.typstFiles(under: root)), ["main.typ", "chapters/a.typ", "chapters/b.typ"])
        XCTAssertEqual(TypstReferenceUpdate.typstFiles(under: root, limit: 2).count, 2)
    }

    func testMovedGivesTheNewPlaceOfWhatMovesWithAFolder() {
        XCTAssertEqual(TypstReferenceUpdate.moved("chapters", from: "chapters", to: "book/chapters"), "book/chapters")
        XCTAssertEqual(TypstReferenceUpdate.moved("chapters/a.typ", from: "chapters", to: "book/chapters"), "book/chapters/a.typ")
        XCTAssertNil(TypstReferenceUpdate.moved("chapters2/a.typ", from: "chapters", to: "x"), "a name that merely starts the same")
        XCTAssertNil(TypstReferenceUpdate.moved("main.typ", from: "chapters", to: "x"))
    }

    func testThePlanNamesEveryFileWhosePathsChange() {
        let files = TypstReferenceUpdate.typstFiles(under: root)
        let plan = TypstReferenceUpdate.plan(files: files, from: "chapters", to: "book/chapters", textOf: text(_:), exists: exists(_:))
        // main reaches a.typ; a.typ (moved) reaches ../img now one level deeper; a.typ and b.typ reach each other unchanged.
        XCTAssertEqual(plan.files.map(\.oldPath), ["chapters/a.typ", "main.typ"])
        XCTAssertEqual(plan.files.first { $0.oldPath == "main.typ" }?.outcome.text, "#include \"book/chapters/a.typ\"\n#image(\"img/x.png\")\n")
        let moved = plan.files.first { $0.oldPath == "chapters/a.typ" }
        XCTAssertEqual(moved?.newPath, "book/chapters/a.typ")
        XCTAssertEqual(moved?.outcome.text, "#image(\"../../img/x.png\")\n#include \"b.typ\"\n")
        XCTAssertEqual(plan.referenceCount, 2)
        XCTAssertFalse(plan.isEmpty)
    }

    func testAMoveThatTouchesNoPathIsAnEmptyPlan() {
        let plan = TypstReferenceUpdate.plan(files: TypstReferenceUpdate.typstFiles(under: root), from: "notes.txt", to: "notes2.txt",
                                             textOf: text(_:), exists: exists(_:))
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(plan.referenceCount, 0)
    }

    func testAFileWhoseTextIsMissingIsLeftOut() {
        let plan = TypstReferenceUpdate.plan(files: ["main.typ"], from: "chapters/a.typ", to: "a.typ", textOf: { _ in nil }, exists: exists(_:))
        XCTAssertTrue(plan.isEmpty)
    }

    func testTheSummaryCountsAndShowsTheFirstPathsWithTheirLines() {
        let plan = TypstReferenceUpdate.plan(files: ["main.typ"], from: "chapters/a.typ", to: "part/a.typ", textOf: text(_:), exists: exists(_:))
        let summary = plan.summary()
        XCTAssertTrue(summary.hasPrefix("1 path in 1 file would change:"), summary)
        XCTAssertTrue(summary.contains("main.typ, line 1: chapters/a.typ → part/a.typ"), summary)
        let many = TypstReferenceUpdate(files: [.init(oldPath: "m.typ", newPath: "m.typ", outcome: .init(
            text: "", changes: (0..<12).map { .init(line: $0, range: NSRange(location: 0, length: 0), old: "a", new: "b") }))], from: "a", to: "b")
        XCTAssertTrue(many.summary(limit: 8).hasSuffix("… and 4 more"), many.summary(limit: 8))
    }

    func testClosedFilesAreWrittenAtTheirNewPlaceAndOpenOnesAreLeftAlone() throws {
        let plan = TypstReferenceUpdate.plan(files: TypstReferenceUpdate.typstFiles(under: root), from: "chapters/a.typ", to: "a.typ",
                                             textOf: text(_:), exists: exists(_:))
        // The caller has moved the file already.
        try fm.moveItem(at: root.appendingPathComponent("chapters/a.typ"), to: root.appendingPathComponent("a.typ"))
        let failed = plan.writeClosedFiles(under: root, isOpen: { $0 == "main.typ" })
        XCTAssertEqual(failed, [])
        XCTAssertEqual(text("a.typ"), "#image(\"img/x.png\")\n#include \"chapters/b.typ\"\n")
        XCTAssertEqual(text("main.typ"), "#include \"chapters/a.typ\"\n#image(\"img/x.png\")\n", "an open file is the caller's to change")
    }

    func testAFileThatCannotBeWrittenIsReported() throws {
        let plan = TypstReferenceUpdate(files: [.init(oldPath: "gone/x.typ", newPath: "gone/x.typ", outcome: .init(text: "t", changes: []))], from: "a", to: "b")
        XCTAssertEqual(plan.writeClosedFiles(under: root, isOpen: { _ in false }), ["gone/x.typ"])
    }
}
