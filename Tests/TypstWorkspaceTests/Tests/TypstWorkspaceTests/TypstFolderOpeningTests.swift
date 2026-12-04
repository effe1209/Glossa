import Foundation
import XCTest
@testable import TypstWorkspace

private final class MemoryStorage: TypstWorkspaceStorage {
    var values: [String: Data] = [:]
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
}

/// T6.5: the ways opening a folder can go.
@MainActor
final class TypstFolderOpeningTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private let owner = NSObject()

    private final class Log {
        var opened: [URL] = []
        var told: [String] = []
        var asked: [(String, [String])] = []
        var activated: [TypstProject] = []
        var tab = UUID()
        var openResult: UUID??
        var activateResult = true
        var choice: String?
    }

    private func manager() -> TypstProjectManager {
        let scope = TypstWorkspaceAccess.Scope(start: { _ in true }, stop: { _ in }, mint: { _ in nil }, resolve: { _ in nil },
                                               exists: { _ in true }, isReadable: { _ in true })
        return TypstProjectManager(store: TypstWorkspaceStore(storage: MemoryStorage()), scope: scope)
    }

    private func seams(_ log: Log) -> TypstFolderOpening.Seams {
        TypstFolderOpening.Seams(
            openFile: { log.opened.append($0); return log.openResult ?? log.tab },
            activate: { log.activated.append($0); return log.activateResult },
            chooseMainFile: { log.asked.append(($0, $1)); return log.choice },
            tell: { log.told.append($0) })
    }

    private func folder(_ name: String, _ files: [String]) throws -> URL {
        let root = base.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for path in files {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        return root
    }

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-fo-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    func testAFolderWithAMainFileOpensItAndTiesTheProjectToTheTab() throws {
        let root = try folder("book", ["main.typ", "chapters/a.typ"])
        let manager = manager(), log = Log()
        let outcome = TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log))
        XCTAssertEqual(outcome, .opened(log.tab))
        XCTAssertEqual(log.opened.map(\.lastPathComponent), ["main.typ"])
        XCTAssertTrue(log.asked.isEmpty, "nothing to ask")
        let project = try XCTUnwrap(manager.project(folder: root))
        XCTAssertTrue(manager.project(owner: owner, tabID: log.tab) === project)
    }

    func testOpeningTheSameFolderAgainBringsItsTabForwardAndOpensNothing() throws {
        let root = try folder("book", ["main.typ"])
        let manager = manager(), log = Log()
        _ = TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log))
        log.opened = []
        let again = TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log))
        XCTAssertEqual(again, .activated)
        XCTAssertTrue(log.opened.isEmpty)
        XCTAssertEqual(manager.projects.count, 1)
        XCTAssertTrue(log.activated.first === manager.projects[0])
    }

    func testAProjectShownNowhereIsShownAgain() throws {
        let root = try folder("book", ["main.typ"])
        let manager = manager(), log = Log()
        _ = TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log))
        log.activateResult = false
        log.tab = UUID()
        let again = TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log))
        XCTAssertEqual(again, .opened(log.tab))
        XCTAssertEqual(manager.projects.count, 1)
        XCTAssertNotNil(manager.project(owner: owner, tabID: log.tab))
    }

    func testSeveralDocumentsAskWhichIsTheMainAndRememberTheAnswer() throws {
        let root = try folder("docs", ["a.typ", "b.typ"])
        let manager = manager(), log = Log()
        log.choice = "b.typ"
        let outcome = TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log))
        XCTAssertEqual(outcome, .opened(log.tab))
        XCTAssertEqual(log.asked.count, 1)
        XCTAssertEqual(log.asked[0].0, "docs")
        XCTAssertEqual(log.asked[0].1, ["a.typ", "b.typ"])
        XCTAssertEqual(log.opened.map(\.lastPathComponent), ["b.typ"])
        XCTAssertEqual(manager.project(folder: root)?.mainFile, .resolved("b.typ", .chosen))
    }

    func testCancellingTheChoiceOpensNothingAndGivesTheFolderBack() throws {
        let root = try folder("docs", ["a.typ", "b.typ"])
        let manager = manager(), log = Log()
        log.choice = nil
        XCTAssertEqual(TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log)), .cancelled)
        XCTAssertTrue(log.opened.isEmpty)
        XCTAssertTrue(log.told.isEmpty, "backing out is not an error")
        XCTAssertTrue(manager.projects.isEmpty)
    }

    func testAChoiceThatCannotBeTheMainIsTreatedAsCancelled() throws {
        let root = try folder("docs", ["a.typ", "b.typ"])
        let manager = manager(), log = Log()
        log.choice = "nonexistent.typ"
        XCTAssertEqual(TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log)), .cancelled)
        XCTAssertTrue(manager.projects.isEmpty)
    }

    func testAFolderWithNoTypstFileSaysSoAndIsNotKeptOpen() throws {
        let root = try folder("empty", ["readme.md"])
        let manager = manager(), log = Log()
        XCTAssertEqual(TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log)), .failed)
        XCTAssertEqual(log.told, ["There is no Typst file in “empty”."])
        XCTAssertTrue(manager.projects.isEmpty)
    }

    func testAFileIsToldItIsNotAFolder() throws {
        let root = try folder("book", ["main.typ"])
        let manager = manager(), log = Log()
        XCTAssertEqual(TypstFolderOpening.run(folder: root.appendingPathComponent("main.typ"), manager: manager, owner: owner, seams: seams(log)), .failed)
        XCTAssertEqual(log.told, ["“main.typ” is not a folder."])
    }

    func testAFolderThatCannotBeReadSaysSo() throws {
        let root = try folder("locked", ["main.typ"])
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        let manager = manager(), log = Log()
        XCTAssertEqual(TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log)), .failed)
        XCTAssertEqual(log.told, ["Glossa can’t read the folder “locked”."])
    }

    func testAMainFileThatWillNotOpenIsToldAndTheProjectIsNotKept() throws {
        let root = try folder("book", ["main.typ"])
        let manager = manager(), log = Log()
        log.openResult = .some(nil)
        XCTAssertEqual(TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log)), .failed)
        XCTAssertEqual(log.told, ["Couldn’t open the main file of “book”."])
        XCTAssertTrue(manager.projects.isEmpty)
    }

    func testAnAlreadyOpenProjectIsNotAskedAboutItsMainFileAgain() throws {
        let root = try folder("docs", ["a.typ", "b.typ"])
        let manager = manager(), log = Log()
        log.choice = "a.typ"
        _ = TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log))
        let asked = log.asked.count
        _ = TypstFolderOpening.run(folder: root, manager: manager, owner: owner, seams: seams(log))
        XCTAssertEqual(log.asked.count, asked)
    }

    func testTheChoiceIsRememberedForTheNextTimeTheFolderOpens() throws {
        let root = try folder("docs", ["a.typ", "b.typ"])
        let storage = MemoryStorage()
        let scope = TypstWorkspaceAccess.Scope(start: { _ in true }, stop: { _ in }, mint: { _ in nil }, resolve: { _ in nil },
                                               exists: { _ in true }, isReadable: { _ in true })
        let log = Log()
        log.choice = "b.typ"
        let first = TypstProjectManager(store: TypstWorkspaceStore(storage: storage), scope: scope)
        _ = TypstFolderOpening.run(folder: root, manager: first, owner: owner, seams: seams(log))
        first.close(first.projects[0])

        let second = TypstProjectManager(store: TypstWorkspaceStore(storage: storage), scope: scope)
        let log2 = Log()
        XCTAssertEqual(TypstFolderOpening.run(folder: root, manager: second, owner: owner, seams: seams(log2)), .opened(log2.tab))
        XCTAssertTrue(log2.asked.isEmpty, "asked once, not at every opening")
        XCTAssertEqual(log2.opened.map(\.lastPathComponent), ["b.typ"])
    }
}
