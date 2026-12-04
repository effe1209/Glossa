import Foundation
import XCTest
@testable import TypstContent

/// T6.1: the permission for a folder is held while needed, given back once, and found again from a bookmark.
final class TypstWorkspaceAccessTests: XCTestCase {
    private let folder = URL(fileURLWithPath: "/work/book", isDirectory: true)
    private let token = Data("bookmark-v1".utf8)

    /// Counts what the system is asked, and answers as the test says.
    private final class Fake {
        var grants = true
        var starts: [URL] = []
        var stops: [URL] = []
        var mints = 0
        var minted: Data? = Data("minted".utf8)
        var resolves: (url: URL, isStale: Bool)?
        var folderExists = true
        var readable = false

        var scope: TypstWorkspaceAccess.Scope {
            TypstWorkspaceAccess.Scope(
                start: { self.starts.append($0); return self.grants },
                stop: { self.stops.append($0) },
                mint: { _ in self.mints += 1; return self.minted },
                resolve: { _ in self.resolves },
                exists: { _ in self.folderExists },
                isReadable: { _ in self.readable })
        }
    }

    // MARK: Held and given back

    func testItOpensThePermissionOnceAndGivesItBackOnce() {
        let fake = Fake()
        let access = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        XCTAssertTrue(access.isOpen)
        XCTAssertEqual(fake.starts, [folder])
        XCTAssertTrue(fake.stops.isEmpty, "held while it is needed")
        access.release()
        XCTAssertFalse(access.isOpen)
        XCTAssertEqual(fake.stops, [folder])
    }

    func testReleasingAgainDoesNothing() {
        let fake = Fake()
        let access = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        access.release(); access.release(); access.release()
        XCTAssertEqual(fake.stops.count, 1)
    }

    func testGoingAwayGivesItBack() {
        let fake = Fake()
        var access: TypstWorkspaceAccess? = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        XCTAssertNotNil(access)
        access = nil
        XCTAssertEqual(fake.stops, [folder])
    }

    func testGoingAwayAfterReleaseGivesItBackOnlyOnce() {
        let fake = Fake()
        var access: TypstWorkspaceAccess? = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        access?.release()
        access = nil
        XCTAssertEqual(fake.stops.count, 1)
    }

    func testAPermissionThatWasNeverGrantedIsNeverClosed() {
        let fake = Fake()
        fake.grants = false
        let access = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        XCTAssertFalse(access.isOpen)
        access.release()
        XCTAssertTrue(fake.stops.isEmpty, "closing a scope that was not opened would take another holder's")
    }

    func testTwoHoldersOfTheSameFolderAreEachBalanced() {
        let fake = Fake()
        var first: TypstWorkspaceAccess? = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        var second: TypstWorkspaceAccess? = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        first?.release(); first = nil
        XCTAssertEqual(fake.stops.count, 1)
        XCTAssertTrue(second!.isOpen)
        second = nil
        XCTAssertEqual(fake.stops.count, 2)
        XCTAssertEqual(fake.starts.count, 2)
    }

    func testReleaseFromManyThreadsClosesOnce() {
        let fake = Fake()
        let access = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        let lock = NSLock()
        var closes = 0
        let counted = TypstWorkspaceAccess.Scope(
            start: { _ in true }, stop: { _ in lock.lock(); closes += 1; lock.unlock() },
            mint: { _ in nil }, resolve: { _ in nil }, exists: { _ in true }, isReadable: { _ in true })
        let shared = TypstWorkspaceAccess(folder: folder, scope: counted)
        DispatchQueue.concurrentPerform(iterations: 200) { _ in shared.release() }
        XCTAssertEqual(closes, 1)
        access.release()
    }

    // MARK: The bookmark

    func testTheBookmarkIsMintedOnceForTheFolder() {
        let fake = Fake()
        let access = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        XCTAssertEqual(access.bookmark, fake.minted)
        XCTAssertEqual(access.bookmark, fake.minted)
        XCTAssertEqual(fake.mints, 1)
    }

    func testABookmarkThatCannotBeMadeIsNilAndNotTriedAgain() {
        let fake = Fake()
        fake.minted = nil
        let access = TypstWorkspaceAccess(folder: folder, scope: fake.scope)
        XCTAssertNil(access.bookmark)
        XCTAssertNil(access.bookmark)
        XCTAssertEqual(fake.mints, 1)
    }

    // MARK: What it covers

    func testItCoversTheFolderAndWhatIsInsideItAndNothingElse() {
        let access = TypstWorkspaceAccess(folder: folder, scope: Fake().scope)
        XCTAssertTrue(access.covers(folder))
        XCTAssertTrue(access.covers(URL(fileURLWithPath: "/work/book/main.typ")))
        XCTAssertTrue(access.covers(URL(fileURLWithPath: "/work/book/chapters/a.typ")))
        XCTAssertTrue(access.covers(URL(fileURLWithPath: "/work/book/../book/x.typ")))
        XCTAssertFalse(access.covers(URL(fileURLWithPath: "/work/bookmarks/x.typ")), "a folder whose name only starts the same")
        XCTAssertFalse(access.covers(URL(fileURLWithPath: "/work")))
        XCTAssertFalse(access.covers(URL(fileURLWithPath: "/elsewhere/book/x.typ")))
        XCTAssertFalse(access.covers(URL(fileURLWithPath: "/work/book/../other/x.typ")))
    }

    // MARK: Finding the folder again

    func testAStoredBookmarkOpensTheFolderAgain() throws {
        let fake = Fake()
        fake.resolves = (folder, false)
        let opened = try TypstWorkspaceAccess.open(bookmark: token, scope: fake.scope).get()
        XCTAssertEqual(opened.access.folder, folder)
        XCTAssertTrue(opened.access.isOpen)
        XCTAssertNil(opened.refreshedBookmark, "nothing to store again")
        XCTAssertEqual(fake.mints, 0, "a bookmark that works is not minted again")
        XCTAssertTrue(fake.stops.isEmpty)
    }

    func testAStaleBookmarkComesBackWithANewOne() throws {
        let fake = Fake()
        fake.resolves = (folder, true)
        let opened = try TypstWorkspaceAccess.open(bookmark: token, scope: fake.scope).get()
        XCTAssertEqual(opened.refreshedBookmark, fake.minted)
        XCTAssertTrue(opened.access.isOpen)
    }

    func testABookmarkThatDoesNotResolveIsReported() {
        let fake = Fake()
        fake.resolves = nil
        guard case .failure(let failure) = TypstWorkspaceAccess.open(bookmark: token, scope: fake.scope) else { return XCTFail() }
        XCTAssertEqual(failure, .unresolvable)
        XCTAssertTrue(fake.starts.isEmpty, "nothing to open")
    }

    func testAFolderThatIsGoneIsReportedAndItsPermissionGivenBack() {
        let fake = Fake()
        fake.resolves = (folder, false)
        fake.folderExists = false
        guard case .failure(let failure) = TypstWorkspaceAccess.open(bookmark: token, scope: fake.scope) else { return XCTFail() }
        XCTAssertEqual(failure, .folderMissing)
        XCTAssertEqual(fake.starts.count, fake.stops.count, "the permission that was opened is closed")
        XCTAssertEqual(fake.stops.count, 1)
    }

    func testAFolderThereWithoutPermissionIsReported() {
        let fake = Fake()
        fake.resolves = (folder, false)
        fake.grants = false
        fake.readable = false
        guard case .failure(let failure) = TypstWorkspaceAccess.open(bookmark: token, scope: fake.scope) else { return XCTFail() }
        XCTAssertEqual(failure, .notPermitted)
        XCTAssertTrue(fake.stops.isEmpty)
    }

    func testAFolderTheAppReachesWithoutAScopeStillOpens() throws {
        let fake = Fake()
        fake.resolves = (folder, false)
        fake.grants = false
        fake.readable = true      // not sandboxed: the system gives no scope, and none is needed
        let opened = try TypstWorkspaceAccess.open(bookmark: token, scope: fake.scope).get()
        XCTAssertFalse(opened.access.isOpen)
        opened.access.release()
        XCTAssertTrue(fake.stops.isEmpty)
    }

    func testAMissingFolderIsReportedBeforeAPermissionProblem() {
        let fake = Fake()
        fake.resolves = (folder, false)
        fake.grants = false
        fake.folderExists = false
        guard case .failure(let failure) = TypstWorkspaceAccess.open(bookmark: token, scope: fake.scope) else { return XCTFail() }
        XCTAssertEqual(failure, .folderMissing)
    }

    // MARK: With the system

    func testARealFolderSurvivesTheRoundTripThroughABookmark() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-ws-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let access = TypstWorkspaceAccess(folder: directory)
        let data = try XCTUnwrap(access.bookmark, "the system makes a bookmark of a folder")
        access.release()

        let opened = try TypstWorkspaceAccess.open(bookmark: data).get()
        XCTAssertEqual(opened.access.folder.resolvingSymlinksInPath().path, directory.resolvingSymlinksInPath().path)
        XCTAssertTrue(opened.access.covers(directory.appendingPathComponent("main.typ")))
        opened.access.release()
    }

    func testARealFolderThatWasRemovedIsReportedAsGone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-ws-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let access = TypstWorkspaceAccess(folder: directory)
        let data = try XCTUnwrap(access.bookmark)
        access.release()
        try FileManager.default.removeItem(at: directory)

        guard case .failure(let failure) = TypstWorkspaceAccess.open(bookmark: data) else { return XCTFail("a removed folder opened") }
        XCTAssertTrue(failure == .unresolvable || failure == .folderMissing, "\(failure)")
    }
}
