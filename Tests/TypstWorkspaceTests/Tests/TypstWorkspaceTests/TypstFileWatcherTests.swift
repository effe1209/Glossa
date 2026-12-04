import CoreServices
import Foundation
import XCTest
@testable import TypstWorkspace

/// T6.8: what the watcher reports, from events made by hand and on a real folder.
final class TypstFileWatcherTests: XCTestCase {
    private var base: URL!
    private var root: URL { base.appendingPathComponent("project", isDirectory: true).resolvingSymlinksInPath() }
    private let fm = FileManager.default
    private typealias Raw = TypstFileWatcher.RawEvent
    private let modified = UInt32(kFSEventStreamEventFlagItemModified)

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-watch-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base.appendingPathComponent("project"), withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    private func batch(_ events: [Raw]) -> TypstFileWatcher.Batch { TypstFileWatcher.batch(from: events, root: root) }
    private func ev(_ path: String, _ flags: UInt32? = nil) -> Raw { Raw(path: root.path + "/" + path, flags: flags ?? modified) }

    // The batch

    func testPathsAreFromTheRootSortedAndOnce() {
        let result = batch([ev("b.typ"), ev("chapters/a.typ"), ev("b.typ"), ev("a.typ")])
        XCTAssertEqual(result.paths, ["a.typ", "b.typ", "chapters/a.typ"])
        XCTAssertFalse(result.rootGone)
        XCTAssertFalse(result.rescan)
    }

    func testHiddenFilesAndFoldersAreNotReported() {
        let result = batch([ev(".DS_Store"), ev(".git/index"), ev("a/.hidden.typ"), ev("main.typ")])
        XCTAssertEqual(result.paths, ["main.typ"])
    }

    func testEventsOutsideTheFolderAreIgnored() {
        let result = batch([Raw(path: base.path + "/other/a.typ", flags: modified), Raw(path: "/etc/hosts", flags: modified), ev("a.typ")])
        XCTAssertEqual(result.paths, ["a.typ"])
    }

    func testAFolderWithTheSamePrefixIsNotInsideTheProject() {
        let result = batch([Raw(path: root.path + "-2/a.typ", flags: modified)])
        XCTAssertTrue(result.isEmpty)
    }

    func testTheRootItselfIsNotAPath() {
        XCTAssertEqual(batch([Raw(path: root.path, flags: modified)]).paths, [])
    }

    func testTheRootGoingAwayIsSaid() {
        let result = batch([Raw(path: root.path, flags: UInt32(kFSEventStreamEventFlagRootChanged))])
        XCTAssertTrue(result.rootGone)
        XCTAssertFalse(result.isEmpty)
    }

    func testLosingTrackIsSaidAsARescan() {
        let result = batch([ev("sub", UInt32(kFSEventStreamEventFlagMustScanSubDirs))])
        XCTAssertTrue(result.rescan)
        XCTAssertFalse(result.isEmpty)
    }

    func testNothingIsEmpty() {
        XCTAssertTrue(batch([]).isEmpty)
        XCTAssertTrue(batch([ev(".x")]).isEmpty)
    }

    func testAnUnresolvedRootStillMatches() {
        // The folder given as /var/... (a link to /private/var/...) and the events as /private/var/...
        let linked = URL(fileURLWithPath: "/var" + root.path.dropFirst("/private/var".count))
        guard root.path.hasPrefix("/private/var") else { return }
        let result = TypstFileWatcher.batch(from: [ev("a.typ")], root: linked)
        XCTAssertEqual(result.paths, ["a.typ"])
    }

    // On a real folder

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var _batches: [TypstFileWatcher.Batch] = []
        var batches: [TypstFileWatcher.Batch] { lock.withLock { _batches } }
        var paths: Set<String> { Set(batches.flatMap(\.paths)) }
        func add(_ batch: TypstFileWatcher.Batch) { lock.withLock { _batches.append(batch) } }
    }

    private func wait(_ timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return condition()
    }

    private func watching(latency: TimeInterval = 0.1) throws -> (TypstFileWatcher, Collector) {
        let collector = Collector()
        let watcher = TypstFileWatcher(root: root, latency: latency) { collector.add($0) }
        XCTAssertTrue(watcher.start())
        // The stream is running a moment before it sees changes.
        Thread.sleep(forTimeInterval: 0.3)
        return (watcher, collector)
    }

    func testAWrittenFileIsReported() throws {
        let (watcher, collector) = try watching()
        defer { watcher.stop() }
        try Data("x".utf8).write(to: root.appendingPathComponent("new.typ"))
        XCTAssertTrue(wait { collector.paths.contains("new.typ") })
    }

    func testAFileInASubfolderIsReportedFromTheRoot() throws {
        try fm.createDirectory(at: root.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        let (watcher, collector) = try watching()
        defer { watcher.stop() }
        try Data("x".utf8).write(to: root.appendingPathComponent("chapters/a.typ"))
        XCTAssertTrue(wait { collector.paths.contains("chapters/a.typ") })
    }

    func testAModifiedDeletedAndRenamedFileAreReported() throws {
        try Data("1".utf8).write(to: root.appendingPathComponent("edit.typ"))
        try Data("1".utf8).write(to: root.appendingPathComponent("gone.typ"))
        try Data("1".utf8).write(to: root.appendingPathComponent("old.typ"))
        let (watcher, collector) = try watching()
        defer { watcher.stop() }
        try Data("2".utf8).write(to: root.appendingPathComponent("edit.typ"))
        try fm.removeItem(at: root.appendingPathComponent("gone.typ"))
        try fm.moveItem(at: root.appendingPathComponent("old.typ"), to: root.appendingPathComponent("new.typ"))
        XCTAssertTrue(wait { ["edit.typ", "gone.typ", "old.typ", "new.typ"].allSatisfy(collector.paths.contains) })
    }

    func testChangesCloseTogetherAreOneBatch() throws {
        let (watcher, collector) = try watching(latency: 0.5)
        defer { watcher.stop() }
        for index in 0..<5 { try Data("x".utf8).write(to: root.appendingPathComponent("f\(index).typ")) }
        XCTAssertTrue(wait { collector.paths.count == 5 })
        XCTAssertEqual(collector.batches.count, 1, "five writes within the latency arrive together")
    }

    func testHiddenChangesAreNotReported() throws {
        let (watcher, collector) = try watching()
        defer { watcher.stop() }
        try Data("x".utf8).write(to: root.appendingPathComponent(".hidden"))
        try Data("x".utf8).write(to: root.appendingPathComponent("seen.typ"))
        XCTAssertTrue(wait { collector.paths.contains("seen.typ") })
        XCTAssertFalse(collector.paths.contains(".hidden"))
    }

    func testNothingIsReportedAfterStop() throws {
        let (watcher, collector) = try watching()
        watcher.stop()
        XCTAssertFalse(watcher.isRunning)
        try Data("x".utf8).write(to: root.appendingPathComponent("late.typ"))
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(collector.batches.isEmpty)
    }

    func testStartTwiceAndStopTwice() throws {
        let watcher = TypstFileWatcher(root: root, latency: 0.1) { _ in }
        XCTAssertTrue(watcher.start())
        XCTAssertTrue(watcher.start())
        XCTAssertTrue(watcher.isRunning)
        watcher.stop()
        watcher.stop()
        XCTAssertFalse(watcher.isRunning)
    }

    func testStartingTwiceDoesNotReportEverythingTwice() throws {
        let collector = Collector()
        let watcher = TypstFileWatcher(root: root, latency: 0.1) { collector.add($0) }
        XCTAssertTrue(watcher.start())
        XCTAssertTrue(watcher.start())
        defer { watcher.stop() }
        Thread.sleep(forTimeInterval: 0.3)
        try Data("x".utf8).write(to: root.appendingPathComponent("once.typ"))
        XCTAssertTrue(wait { collector.paths.contains("once.typ") })
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(collector.batches.filter { $0.paths.contains("once.typ") }.count, 1)
    }

    func testTheFolderBeingDeletedIsReported() throws {
        let (watcher, collector) = try watching()
        defer { watcher.stop() }
        try fm.removeItem(at: root)
        XCTAssertTrue(wait { collector.batches.contains { $0.rootGone } })
    }

    func testAWatcherThatGoesAwayStops() throws {
        let collector = Collector()
        var watcher: TypstFileWatcher? = TypstFileWatcher(root: root, latency: 0.1) { collector.add($0) }
        XCTAssertTrue(watcher!.start())
        watcher = nil
        try Data("x".utf8).write(to: root.appendingPathComponent("late.typ"))
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(collector.batches.isEmpty)
    }
}
