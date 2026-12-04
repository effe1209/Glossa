import Foundation
import XCTest
@testable import TypstContent

/// The folders the reader allowed are remembered, and opened again with no panel.
@MainActor
final class TypstFolderAccessKeeperTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/work/book", isDirectory: true)
    private let document = URL(fileURLWithPath: "/work/book/main.typ")

    private final class Fake {
        var starts: [URL] = []
        var stops: [URL] = []
        var resolved: (url: URL, isStale: Bool)?
        var mintCount = 0
        var scope: TypstWorkspaceAccess.Scope {
            TypstWorkspaceAccess.Scope(
                start: { self.starts.append($0); return true },
                stop: { self.stops.append($0) },
                mint: { url in self.mintCount += 1; return Data("bm:\(url.path)#\(self.mintCount)".utf8) },
                resolve: { _ in self.resolved },
                exists: { _ in true },
                isReadable: { _ in true })
        }
    }

    private func keeper(_ fake: Fake, grants: TypstFolderGrants) -> TypstFolderAccessKeeper {
        TypstFolderAccessKeeper(grants: grants, scope: fake.scope)
    }

    // MARK: Grants

    func testAGrantCoversItsFolderAndWhatIsBelowItAndNotASiblingWithTheSameStart() {
        let grants = TypstFolderGrants.inMemory()
        grants.save(folder: folder, bookmark: Data("a".utf8))
        XCTAssertEqual(grants.grant(covering: folder)?.bookmark, Data("a".utf8))
        XCTAssertNotNil(grants.grant(covering: URL(fileURLWithPath: "/work/book/chapters")))
        XCTAssertNil(grants.grant(covering: URL(fileURLWithPath: "/work/bookmarks")))
        XCTAssertNil(grants.grant(covering: URL(fileURLWithPath: "/work")))
    }

    func testTheNearestGrantWins() {
        let grants = TypstFolderGrants.inMemory()
        grants.save(folder: URL(fileURLWithPath: "/work"), bookmark: Data("outer".utf8))
        grants.save(folder: folder, bookmark: Data("inner".utf8))
        XCTAssertEqual(grants.grant(covering: URL(fileURLWithPath: "/work/book/x"))?.bookmark, Data("inner".utf8))
        XCTAssertEqual(grants.grant(covering: URL(fileURLWithPath: "/work/other"))?.bookmark, Data("outer".utf8))
    }

    func testGrantsSurviveInTheDefaultsAndCanBeRemoved() throws {
        let suite = "glossa.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        TypstFolderGrants.defaults(defaults).save(folder: folder, bookmark: Data("a".utf8))
        let later = TypstFolderGrants.defaults(defaults)
        let found = try XCTUnwrap(later.grant(covering: document))
        XCTAssertEqual(found.bookmark, Data("a".utf8))
        later.remove(folder: found.folder)
        XCTAssertNil(TypstFolderGrants.defaults(defaults).grant(covering: document), "gone for the next launch too")
    }

    // MARK: The keeper

    func testWithNoGrantNothingIsOpened() {
        let fake = Fake()
        let keeper = keeper(fake, grants: .inMemory())
        XCTAssertFalse(keeper.restore(for: document))
        XCTAssertTrue(fake.starts.isEmpty)
        XCTAssertNil(keeper.access)
    }

    func testAFolderTheReaderAllowedIsHeldAndRemembered() {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        let keeper = keeper(fake, grants: grants)
        keeper.adopt(folder)
        XCTAssertTrue(keeper.covers(document))
        XCTAssertEqual(fake.starts, [folder])
        XCTAssertNotNil(grants.grant(covering: document), "remembered for the next launch")
    }

    func testNextTimeTheFolderOpensFromTheRememberedGrantWithNoQuestion() {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        keeper(fake, grants: grants).adopt(folder)

        let next = Fake()
        next.resolved = (folder, false)
        let again = keeper(next, grants: grants)
        XCTAssertTrue(again.restore(for: document))
        XCTAssertEqual(next.starts, [folder])
        XCTAssertTrue(again.covers(document))
        XCTAssertNotNil(grants.grant(covering: document), "kept")
    }

    func testAGrantOfAnOuterFolderServesADocumentInsideIt() {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        grants.save(folder: folder, bookmark: Data("a".utf8))
        fake.resolved = (folder, false)
        let keeper = keeper(fake, grants: grants)
        XCTAssertTrue(keeper.restore(for: URL(fileURLWithPath: "/work/book/chapters/a.typ")))
    }

    func testRestoringTwiceDoesNotOpenTheFolderTwice() {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        grants.save(folder: folder, bookmark: Data("a".utf8))
        fake.resolved = (folder, false)
        let keeper = keeper(fake, grants: grants)
        keeper.restore(for: document)
        keeper.restore(for: document)
        XCTAssertEqual(fake.starts.count, 1)
    }

    func testAStaleGrantIsRenewed() {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        grants.save(folder: folder, bookmark: Data("old".utf8))
        fake.resolved = (folder, true)
        XCTAssertTrue(keeper(fake, grants: grants).restore(for: document))
        XCTAssertNotEqual(grants.grant(covering: document)?.bookmark, Data("old".utf8))
    }

    func testAGrantThatDoesNotWorkAnyMoreIsForgottenSoTheReaderIsAskedAgain() {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        grants.save(folder: folder, bookmark: Data("old".utf8))
        fake.resolved = nil
        let keeper = keeper(fake, grants: grants)
        XCTAssertFalse(keeper.restore(for: document))
        XCTAssertNil(grants.grant(covering: document))
        XCTAssertNil(keeper.access)
    }

    func testAnotherFolderReplacesTheHeldOneAndGivesItBack() {
        let fake = Fake()
        let keeper = keeper(fake, grants: .inMemory())
        keeper.adopt(folder)
        keeper.adopt(URL(fileURLWithPath: "/other", isDirectory: true))
        XCTAssertEqual(fake.stops, [folder])
        XCTAssertTrue(keeper.covers(URL(fileURLWithPath: "/other/x.typ")))
        XCTAssertFalse(keeper.covers(document))
    }

    func testReleaseGivesTheFolderBackOnce() {
        let fake = Fake()
        let keeper = keeper(fake, grants: .inMemory())
        keeper.adopt(folder)
        keeper.release()
        keeper.release()
        XCTAssertEqual(fake.stops, [folder])
        XCTAssertFalse(keeper.covers(document))
    }

    // MARK: In the tab

    private func tab(_ keeper: TypstFolderAccessKeeper) throws -> (TypstContent, URL, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-keeper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("a.typ")
        try Data("x".utf8).write(to: file)
        let content = try TypstContent(contentsOf: file)
        content.folderAccess = keeper
        return (content, dir, { try? FileManager.default.removeItem(at: dir) })
    }

    func testTheTabDoesNotAskWhenAGrantIsRemembered() throws {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        let keeper = keeper(fake, grants: grants)
        let (content, dir, cleanup) = try tab(keeper)
        defer { cleanup() }
        grants.save(folder: dir, bookmark: Data("a".utf8))
        fake.resolved = (dir, false)
        var asked = 0
        let allowed = content.allowFolder(dir) { _ in asked += 1; return nil }
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(allowed, dir)
    }

    func testTheTabAsksWhenNothingIsRememberedAndRemembersTheAnswer() throws {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        let (content, dir, cleanup) = try tab(keeper(fake, grants: grants))
        defer { cleanup() }
        var asked: [URL] = []
        let allowed = content.allowFolder(dir) { asked.append($0); return dir }
        XCTAssertEqual(asked, [dir])
        XCTAssertEqual(allowed, dir)
        XCTAssertNotNil(grants.grant(covering: dir))
        XCTAssertTrue(content.folderAccess.covers(dir.appendingPathComponent("a.typ")))
    }

    func testARefusalHoldsAndRemembersNothing() throws {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        let (content, dir, cleanup) = try tab(keeper(fake, grants: grants))
        defer { cleanup() }
        XCTAssertNil(content.allowFolder(dir) { _ in nil })
        XCTAssertNil(grants.grant(covering: dir))
        XCTAssertTrue(fake.starts.isEmpty)
    }

    func testClosingTheTabGivesTheFolderBack() throws {
        let fake = Fake()
        let (content, dir, cleanup) = try tab(keeper(fake, grants: .inMemory()))
        defer { cleanup() }
        _ = content.allowFolder(dir) { _ in dir }
        content.cleanup()
        XCTAssertEqual(fake.stops.count, 1)
    }

    func testSaveAsIntoAFolderAllowedBeforeNeedsNoPanel() throws {
        let fake = Fake()
        let grants = TypstFolderGrants.inMemory()
        let (content, dir, cleanup) = try tab(keeper(fake, grants: grants))
        defer { cleanup() }
        let target = dir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        grants.save(folder: target, bookmark: Data("a".utf8))
        fake.resolved = (target, false)
        XCTAssertTrue(content.saveAsSync(to: target.appendingPathComponent("b.typ"), isSecurityScoped: false))
        XCTAssertTrue(content.folderAccess.covers(target.appendingPathComponent("b.typ")), "opened from the remembered grant")
    }

    func testWhatIsTiedToTheTabRunsOnceWhenItGoesAway() throws {
        let (content, _, cleanup) = try tab(keeper(Fake(), grants: .inMemory()))
        defer { cleanup() }
        var ended = 0
        content.onCleanup = { ended += 1 }
        content.cleanup()
        content.cleanup()
        XCTAssertEqual(ended, 1, "a project opened with the tab is closed with it, once")
    }
}
