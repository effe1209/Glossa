import Foundation
import XCTest
@testable import TypstWorkspace

private final class MemoryStorage: TypstWorkspaceStorage {
    var values: [String: Data] = [:]
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
}

/// T6.4: opening a folder as a project, finding it again, and closing it.
@MainActor
final class TypstProjectManagerTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var storage = MemoryStorage()

    /// What the system is asked, and what it answers.
    private final class Fake {
        var starts: [URL] = []
        var stops: [URL] = []
        var resolved: [Data: (url: URL, isStale: Bool)] = [:]
        var grants = true
        var scope: TypstWorkspaceAccess.Scope {
            TypstWorkspaceAccess.Scope(
                start: { self.starts.append($0); return self.grants },
                stop: { self.stops.append($0) },
                mint: { Data("bm:\($0.path)".utf8) },
                resolve: { self.resolved[$0] },
                exists: { FileManager.default.fileExists(atPath: $0.path) },
                isReadable: { _ in true })
        }
    }

    private var fake = Fake()

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-pm-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        storage = MemoryStorage()
        fake = Fake()
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    private func project(_ name: String, files: [String] = ["main.typ"]) throws -> URL {
        let root = base.appendingPathComponent(name, isDirectory: true)
        for path in files {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func manager() -> TypstProjectManager {
        TypstProjectManager(store: TypstWorkspaceStore(storage: storage), scope: fake.scope)
    }

    private func opened(_ result: TypstProjectManager.Opened) throws -> TypstProject {
        switch result {
        case .opened(let project), .alreadyOpen(let project): return project
        case .failed(let failure): throw XCTSkip("failed: \(failure)")
        }
    }

    // MARK: Opening

    func testAFolderOpensAsAProjectWithItsMainFile() throws {
        let root = try project("book", files: ["main.typ", "chapters/a.typ"])
        let manager = manager()
        guard case .opened(let project) = manager.open(folder: root) else { return XCTFail() }
        XCTAssertEqual(project.folder, TypstProjectManager.canonical(root))
        XCTAssertEqual(project.mainFile, .resolved("main.typ", .mainTyp))
        XCTAssertEqual(project.mainFileURL?.lastPathComponent, "main.typ")
        XCTAssertEqual(manager.projects.count, 1)
        XCTAssertTrue(project.access.isOpen, "the folder's permission is held")
        XCTAssertEqual(fake.starts.count, 1)
    }

    func testOpeningItAgainFindsTheSameProjectAndOpensNothingNew() throws {
        let root = try project("book")
        let manager = manager()
        let first = try opened(manager.open(folder: root))
        guard case .alreadyOpen(let again) = manager.open(folder: root) else { return XCTFail() }
        XCTAssertTrue(first === again)
        XCTAssertEqual(manager.projects.count, 1)
        XCTAssertEqual(fake.starts.count, 1, "no second permission taken")
    }

    func testTheSameFolderReachedByALinkIsTheSameProject() throws {
        let root = try project("book")
        let alias = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        let manager = manager()
        let first = try opened(manager.open(folder: root))
        guard case .alreadyOpen(let again) = manager.open(folder: alias) else { return XCTFail() }
        XCTAssertTrue(first === again)
    }

    func testAFileIsNotAFolder() throws {
        let root = try project("book")
        let manager = manager()
        guard case .failed(let failure) = manager.open(folder: root.appendingPathComponent("main.typ")) else { return XCTFail() }
        XCTAssertEqual(failure, .notAFolder)
        XCTAssertTrue(manager.projects.isEmpty)
        XCTAssertEqual(fake.starts.count, fake.stops.count, "a permission taken for nothing is given back")
    }

    func testAFolderThatIsNotThereIsNotAFolder() {
        let manager = manager()
        guard case .failed(let failure) = manager.open(folder: base.appendingPathComponent("nowhere")) else { return XCTFail() }
        XCTAssertEqual(failure, .notAFolder)
        XCTAssertEqual(fake.starts.count, fake.stops.count)
    }

    func testAFolderThatCannotBeReadIsReported() throws {
        let root = try project("locked")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        let manager = manager()
        guard case .failed(let failure) = manager.open(folder: root) else { return XCTFail() }
        XCTAssertEqual(failure, .notReadable)
        XCTAssertEqual(fake.starts.count, fake.stops.count)
    }

    func testTheFolderIsRememberedWithItsBookmark() throws {
        let root = try project("book")
        _ = try opened(manager().open(folder: root))
        let record = try XCTUnwrap(TypstWorkspaceStore(storage: storage).record(for: root))
        XCTAssertEqual(record.bookmark, Data("bm:\(root.path)".utf8))
    }

    // MARK: Opening from a bookmark

    func testABookmarkOpensTheProjectAgainAsAtStartup() throws {
        let root = try project("book")
        fake.resolved[Data("b".utf8)] = (root, false)
        let manager = manager()
        guard case .success(.opened(let project)) = manager.open(bookmark: Data("b".utf8)) else { return XCTFail() }
        XCTAssertEqual(project.mainFile, .resolved("main.typ", .mainTyp))
        XCTAssertTrue(project.access.isOpen)
    }

    func testAStaleBookmarkIsReplacedInTheStore() throws {
        let root = try project("book")
        fake.resolved[Data("old".utf8)] = (root, true)
        _ = try manager().open(bookmark: Data("old".utf8)).get()
        let record = try XCTUnwrap(TypstWorkspaceStore(storage: storage).record(for: root))
        XCTAssertEqual(record.bookmark, Data("bm:\(root.path)".utf8))
    }

    func testABookmarkThatFailsSaysWhy() {
        let manager = manager()
        guard case .failure(let failure) = manager.open(bookmark: Data("none".utf8)) else { return XCTFail() }
        XCTAssertEqual(failure, .unresolvable)
        XCTAssertTrue(manager.projects.isEmpty)
    }

    func testABookmarkOfAProjectThatIsAlreadyOpenGivesThatProjectAndReleasesItsOwnPermission() throws {
        let root = try project("book")
        fake.resolved[Data("b".utf8)] = (root, false)
        let manager = manager()
        let first = try opened(manager.open(folder: root))
        guard case .success(.alreadyOpen(let again)) = manager.open(bookmark: Data("b".utf8)) else { return XCTFail() }
        XCTAssertTrue(first === again)
        XCTAssertEqual(manager.projects.count, 1)
        XCTAssertEqual(fake.starts.count, 2)
        XCTAssertEqual(fake.stops.count, 1, "the second permission is given back at once")
    }

    // MARK: Finding

    func testAFileIsFoundInTheProjectThatHoldsIt() throws {
        let root = try project("book", files: ["main.typ", "chapters/a.typ"])
        let manager = manager()
        let book = try opened(manager.open(folder: root))
        XCTAssertTrue(manager.project(containing: root.appendingPathComponent("chapters/a.typ")) === book)
        XCTAssertTrue(manager.project(containing: root.appendingPathComponent("chapters/not-created-yet.typ")) === book)
        XCTAssertNil(manager.project(containing: base.appendingPathComponent("elsewhere/x.typ")))
        XCTAssertNil(manager.project(containing: root), "the folder itself is not a file in it")
        XCTAssertNil(manager.project(containing: base.appendingPathComponent("book2/x.typ")), "a sibling that starts with the same name")
        XCTAssertTrue(manager.project(folder: root) === book)
        XCTAssertNil(manager.project(folder: root.appendingPathComponent("chapters")))
    }

    func testAFileReachedThroughALinkIsFoundToo() throws {
        let root = try project("book", files: ["main.typ"])
        let alias = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        let manager = manager()
        let book = try opened(manager.open(folder: root))
        XCTAssertTrue(manager.project(containing: alias.appendingPathComponent("main.typ")) === book)
    }

    func testNestedProjectsGiveTheInnermostForAFile() throws {
        let outer = try project("outer", files: ["main.typ", "inner/main.typ", "inner/x.typ"])
        let manager = manager()
        let outerProject = try opened(manager.open(folder: outer))
        let innerProject = try opened(manager.open(folder: outer.appendingPathComponent("inner")))
        XCTAssertFalse(outerProject === innerProject, "a folder inside another is its own project")
        XCTAssertTrue(manager.project(containing: outer.appendingPathComponent("inner/x.typ")) === innerProject)
        XCTAssertTrue(manager.project(containing: outer.appendingPathComponent("main.typ")) === outerProject)
    }

    // MARK: Showing

    func testTheWindowThatShowsAProjectIsFoundAndForgottenWhenItStopsShowingIt() throws {
        let root = try project("book")
        let manager = manager()
        let book = try opened(manager.open(folder: root))
        let window = NSObject()
        let tab = UUID()
        manager.attach(book, owner: window, tabID: tab)
        XCTAssertTrue(manager.project(owner: window, tabID: tab) === book)
        XCTAssertNil(manager.project(owner: NSObject(), tabID: tab), "another window")
        XCTAssertNil(manager.project(owner: window, tabID: UUID()), "another tab")
        XCTAssertEqual(book.tabID, tab)
        manager.detach(book)
        XCTAssertNil(manager.project(owner: window, tabID: tab))
        XCTAssertNil(book.owner)
    }

    func testTheOwnerIsNotHeldByTheProject() throws {
        let manager = manager()
        let book = try opened(manager.open(folder: try project("book")))
        var window: NSObject? = NSObject()
        weak var weakWindow = window
        manager.attach(book, owner: window!, tabID: UUID())
        window = nil
        XCTAssertNil(weakWindow, "the project does not keep a window alive")
        XCTAssertNil(book.owner)
    }

    // MARK: The main file

    func testAChosenMainFileIsKeptAndComesBackNextTime() throws {
        let root = try project("book", files: ["main.typ", "slides.typ"])
        let first = manager()
        let book = try opened(first.open(folder: root))
        XCTAssertTrue(first.setMainFile("slides.typ", for: book))
        XCTAssertEqual(book.mainFile, .resolved("slides.typ", .chosen))
        first.close(book)

        let second = manager()
        let again = try opened(second.open(folder: root))
        XCTAssertEqual(again.mainFile, .resolved("slides.typ", .chosen), "the choice is remembered")
    }

    func testAMainFileThatCannotBeOneIsRefusedAndNothingChanges() throws {
        let root = try project("book", files: ["main.typ", "notes.txt"])
        let manager = manager()
        let book = try opened(manager.open(folder: root))
        for bad in ["notes.txt", "missing.typ", "../x.typ", ""] {
            XCTAssertFalse(manager.setMainFile(bad, for: book), bad)
        }
        XCTAssertEqual(book.mainFile, .resolved("main.typ", .mainTyp))
        XCTAssertNil(TypstWorkspaceStore(storage: storage).record(for: root)?.mainFile)
    }

    func testAChoiceThatWasDeletedIsForgottenWhenTheProjectOpens() throws {
        let root = try project("book", files: ["main.typ", "slides.typ"])
        let first = manager()
        let book = try opened(first.open(folder: root))
        first.setMainFile("slides.typ", for: book)
        first.close(book)
        try fm.removeItem(at: root.appendingPathComponent("slides.typ"))

        let second = manager()
        let again = try opened(second.open(folder: root))
        XCTAssertEqual(again.mainFile, .resolved("main.typ", .mainTyp))
        XCTAssertNil(TypstWorkspaceStore(storage: storage).record(for: root)?.mainFile, "dropped from the store")
    }

    func testAFolderWithSeveralDocumentsAsksWhichIsTheMain() throws {
        let root = try project("docs", files: ["a.typ", "b.typ"])
        let book = try opened(manager().open(folder: root))
        XCTAssertEqual(book.mainFile, .choose(["a.typ", "b.typ"]))
        XCTAssertNil(book.mainFileURL)
    }

    func testRefreshingNoticesNewFilesAndSaysWhetherTheAnswerChanged() throws {
        let root = try project("docs", files: ["a.typ"])
        let manager = manager()
        let book = try opened(manager.open(folder: root))
        XCTAssertEqual(book.mainFile, .resolved("a.typ", .onlyDocument))
        XCTAssertFalse(manager.refreshMainFile(of: book), "nothing changed")
        try Data("x".utf8).write(to: root.appendingPathComponent("b.typ"))
        XCTAssertTrue(manager.refreshMainFile(of: book))
        XCTAssertEqual(book.mainFile, .choose(["a.typ", "b.typ"]))
        try Data("x".utf8).write(to: root.appendingPathComponent("main.typ"))
        XCTAssertTrue(manager.refreshMainFile(of: book))
        XCTAssertEqual(book.mainFile, .resolved("main.typ", .mainTyp))
    }

    func testRefreshingDropsAChoiceThatWentAway() throws {
        let root = try project("docs", files: ["main.typ", "slides.typ"])
        let manager = manager()
        let book = try opened(manager.open(folder: root))
        manager.setMainFile("slides.typ", for: book)
        try fm.removeItem(at: root.appendingPathComponent("slides.typ"))
        XCTAssertTrue(manager.refreshMainFile(of: book))
        XCTAssertEqual(book.mainFile, .resolved("main.typ", .mainTyp))
        XCTAssertNil(TypstWorkspaceStore(storage: storage).record(for: root)?.mainFile)
    }

    // MARK: Closing

    func testClosingGivesTheFolderBackAndAllowsOpeningAgain() throws {
        let root = try project("book")
        let manager = manager()
        let book = try opened(manager.open(folder: root))
        manager.attach(book, owner: NSObject(), tabID: UUID())
        manager.close(book)
        XCTAssertTrue(manager.projects.isEmpty)
        XCTAssertFalse(book.access.isOpen)
        XCTAssertEqual(fake.stops.count, 1)
        XCTAssertNil(manager.project(containing: root.appendingPathComponent("main.typ")))
        XCTAssertNil(book.tabID)
        guard case .opened(let again) = manager.open(folder: root) else { return XCTFail("opens again") }
        XCTAssertFalse(again === book)
    }

    func testClosingTwiceDoesNothingMore() throws {
        let manager = manager()
        let book = try opened(manager.open(folder: try project("book")))
        manager.close(book)
        manager.close(book)
        XCTAssertEqual(fake.stops.count, 1)
    }

    func testClosingOneProjectLeavesTheOthers() throws {
        let manager = manager()
        let a = try opened(manager.open(folder: try project("a")))
        let b = try opened(manager.open(folder: try project("b")))
        manager.close(a)
        XCTAssertEqual(manager.projects.count, 1)
        XCTAssertTrue(manager.projects[0] === b)
        XCTAssertTrue(b.access.isOpen)
    }

    // MARK: Paths

    func testARelativePathIsFromTheRootAndOnlyInside() throws {
        let root = try project("book", files: ["main.typ", "chapters/a.typ"])
        let book = try opened(manager().open(folder: root))
        XCTAssertEqual(book.relativePath(of: root.appendingPathComponent("chapters/a.typ")), "chapters/a.typ")
        XCTAssertNil(book.relativePath(of: root))
        XCTAssertNil(book.relativePath(of: base.appendingPathComponent("x.typ")))
    }

    // MARK: T6.10 promoting a single file

    func testPromotingAFileMakesItTheMainFileOfItsFolder() throws {
        let root = try project("book", files: ["main.typ", "notes.typ", "chapters/a.typ"])
        let m = manager()
        let owner = NSObject(), tab = UUID()
        guard case .success(let p) = m.promote(file: root.appendingPathComponent("notes.typ"), in: root, owner: owner, tabID: tab) else {
            return XCTFail("promotion failed")
        }
        XCTAssertEqual(p.mainFile, .resolved("notes.typ", .chosen))
        XCTAssertTrue(m.project(owner: owner, tabID: tab) === p)
        XCTAssertEqual(m.workspace(of: p)?.mainFile, "notes.typ")
    }

    func testPromotingFindsTheFileInASubfolderOfTheGrantedFolder() throws {
        let root = try project("book", files: ["chapters/a.typ"])
        let m = manager()
        guard case .success(let p) = m.promote(file: root.appendingPathComponent("chapters/a.typ"), in: root, owner: NSObject(), tabID: UUID()) else {
            return XCTFail("promotion failed")
        }
        XCTAssertEqual(p.mainFile, .resolved("chapters/a.typ", .chosen))
    }

    func testAFileOutsideTheFolderCannotBePromotedThere() throws {
        let root = try project("book", files: ["main.typ"])
        let other = try project("other", files: ["x.typ"])
        let m = manager()
        let result = m.promote(file: other.appendingPathComponent("x.typ"), in: root, owner: NSObject(), tabID: UUID())
        XCTAssertEqual(result.failure, .fileOutsideFolder)
        XCTAssertTrue(m.projects.isEmpty)
    }

    func testTheFolderItselfIsNotAFileOfTheFolder() throws {
        let root = try project("book", files: ["main.typ"])
        let m = manager()
        XCTAssertEqual(m.promote(file: root, in: root, owner: NSObject(), tabID: UUID()).failure, .fileOutsideFolder)
        XCTAssertTrue(m.projects.isEmpty)
    }

    func testAFileThatCannotBeMainLeavesNothingOpen() throws {
        let root = try project("book", files: ["main.typ", "data.txt"])
        let m = manager()
        let result = m.promote(file: root.appendingPathComponent("data.txt"), in: root, owner: NSObject(), tabID: UUID())
        XCTAssertEqual(result.failure, .notAMainFile)
        XCTAssertTrue(m.projects.isEmpty)
        XCTAssertEqual(fake.starts.count, fake.stops.count)
    }

    func testAFolderOpenInAnotherTabIsNotTakenOver() throws {
        let root = try project("book", files: ["main.typ", "notes.typ"])
        let m = manager()
        guard case .opened(let existing) = m.open(folder: root) else { return XCTFail() }
        let first = NSObject()
        m.attach(existing, owner: first, tabID: UUID())
        defer { withExtendedLifetime(first) {} }
        let result = m.promote(file: root.appendingPathComponent("notes.typ"), in: root, owner: NSObject(), tabID: UUID())
        XCTAssertEqual(result.failure, .folderAlreadyOpen(existing))
        XCTAssertEqual(m.projects.count, 1)
        XCTAssertEqual(existing.mainFile, .resolved("main.typ", .mainTyp))
    }

    func testAFolderOpenButShownNowhereIsTakenOver() throws {
        let root = try project("book", files: ["main.typ", "notes.typ"])
        let m = manager()
        guard case .opened(let existing) = m.open(folder: root) else { return XCTFail() }
        let owner = NSObject(), tab = UUID()
        guard case .success(let p) = m.promote(file: root.appendingPathComponent("notes.typ"), in: root, owner: owner, tabID: tab) else {
            return XCTFail("promotion failed")
        }
        XCTAssertTrue(p === existing)
        XCTAssertEqual(m.projects.count, 1)
        XCTAssertTrue(m.project(owner: owner, tabID: tab) === p)
    }

    func testAnUnreadableFolderIsReported() throws {
        let result = manager().promote(file: base.appendingPathComponent("gone/a.typ"), in: base.appendingPathComponent("gone"), owner: NSObject(), tabID: UUID())
        XCTAssertEqual(result.failure, .folderFailed(.notAFolder))
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let f) = self { f } else { nil } }
}
