import Foundation
import XCTest
@testable import TypstContent

/// The package cache: what it lists, what it frees, and that nothing outside it is ever touched.
final class TypstPackageCacheTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var root: URL!
    private var cache: TypstPackageCache!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-cache-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("cache", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        cache = TypstPackageCache(root: root)
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    private func put(_ name: String, _ version: String, bytes: Int = 100, in namespace: String = "preview") throws {
        let folder = root.appendingPathComponent("\(namespace)/\(name)/\(version)", isDirectory: true)
        try fm.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: folder.appendingPathComponent("lib.typ"))
        try Data(count: bytes).write(to: folder.appendingPathComponent("src/more.typ"))
    }

    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(path).path) }

    // MARK: Listing

    func testAnEmptyOrMissingCacheListsNothing() {
        XCTAssertEqual(cache.entries(), [])
        XCTAssertEqual(TypstPackageCache(root: base.appendingPathComponent("nowhere")).entries(), [])
        XCTAssertEqual(cache.totalBytes(), 0)
    }

    func testPackagesAreListedByNameAndThenByVersionAsNumbers() throws {
        try put("zebra", "1.0.0")
        try put("alpha", "0.10.0")
        try put("alpha", "0.9.0")
        try put("alpha", "0.2.1")
        XCTAssertEqual(cache.entries().map(\.spec), [
            "@preview/alpha:0.2.1", "@preview/alpha:0.9.0", "@preview/alpha:0.10.0", "@preview/zebra:1.0.0",
        ])
    }

    func testEachEntryHasTheSizeOfItsFilesIncludingSubfolders() throws {
        try put("big", "1.0.0", bytes: 50_000)
        try put("small", "1.0.0", bytes: 10)
        let entries = Dictionary(uniqueKeysWithValues: cache.entries().map { ($0.name, $0.bytes) })
        XCTAssertGreaterThanOrEqual(entries["big"] ?? 0, 100_000, "both files count")
        XCTAssertLessThan(entries["small"] ?? .max, 100_000)
        XCTAssertGreaterThanOrEqual(cache.totalBytes(), (entries["big"] ?? 0) + (entries["small"] ?? 0))
    }

    func testStrayFilesHiddenFoldersAndLinksAreNotPackages() throws {
        try put("real", "1.0.0")
        try Data("x".utf8).write(to: root.appendingPathComponent("preview/stray.txt"))
        try fm.createDirectory(at: root.appendingPathComponent("preview/.hidden/1.0.0"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("preview/real/notes.txt"))
        let elsewhere = base.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent("preview/linked"), withDestinationURL: elsewhere)
        XCTAssertEqual(cache.entries().map(\.spec), ["@preview/real:1.0.0"])
    }

    func testOnlyThePreviewNamespaceIsListed() throws {
        try put("mine", "1.0.0", in: "local")
        try put("theirs", "1.0.0")
        XCTAssertEqual(cache.entries().map(\.name), ["theirs"])
    }

    // MARK: Removing

    func testRemovingAVersionKeepsTheOthersAndTheLastOneTakesTheNameWithIt() throws {
        try put("pkg", "1.0.0")
        try put("pkg", "2.0.0")
        XCTAssertTrue(cache.remove(name: "pkg", version: "1.0.0"))
        XCTAssertFalse(exists("preview/pkg/1.0.0"))
        XCTAssertTrue(exists("preview/pkg/2.0.0"))
        XCTAssertTrue(cache.remove(name: "pkg", version: "2.0.0"))
        XCTAssertFalse(exists("preview/pkg"), "no version left, no folder")
        XCTAssertTrue(exists("preview"))
    }

    func testRemovingWhatIsNotThereIsFalse() {
        XCTAssertFalse(cache.remove(name: "ghost", version: "1.0.0"))
    }

    func testANameThatLeadsOutOfTheCacheRemovesNothing() throws {
        let outside = base.appendingPathComponent("outside")
        try fm.createDirectory(at: outside.appendingPathComponent("1.0.0"), withIntermediateDirectories: true)
        try put("pkg", "1.0.0")
        XCTAssertFalse(cache.remove(name: "../../outside", version: "1.0.0"))
        XCTAssertFalse(cache.remove(name: "pkg", version: ".."))
        XCTAssertFalse(cache.remove(name: "pkg", version: ""), "an empty version would be the whole package")
        XCTAssertTrue(exists("preview/pkg/1.0.0"))
        XCTAssertFalse(cache.remove(name: "", version: "1.0.0"))
        XCTAssertFalse(cache.remove(name: ".", version: "."))
        XCTAssertFalse(cache.remove(name: "pkg/1.0.0", version: "x"))
        XCTAssertTrue(fm.fileExists(atPath: outside.appendingPathComponent("1.0.0").path))
        XCTAssertTrue(exists("preview/pkg/1.0.0"))
    }

    func testALinkIsNotFollowedWhenRemoving() throws {
        let target = base.appendingPathComponent("precious")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: target.appendingPathComponent("f.txt"))
        try fm.createDirectory(at: root.appendingPathComponent("preview/pkg"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent("preview/pkg/1.0.0"), withDestinationURL: target)
        XCTAssertFalse(cache.remove(name: "pkg", version: "1.0.0"))
        XCTAssertTrue(fm.fileExists(atPath: target.appendingPathComponent("f.txt").path))
    }

    // MARK: Clearing

    func testClearingEmptiesTheCacheAndSaysWhatItFreed() throws {
        try put("a", "1.0.0", bytes: 20_000)
        try put("b", "1.0.0", bytes: 20_000)
        try Data("partial".utf8).write(to: root.appendingPathComponent("preview/.tmp-download"))
        try put("old", "1.0.0", in: "other-namespace")
        let before = cache.totalBytes()
        XCTAssertGreaterThan(before, 0)
        XCTAssertEqual(cache.clear(), before)
        XCTAssertEqual(cache.entries(), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [])
        XCTAssertTrue(fm.fileExists(atPath: root.path), "the folder itself stays")
    }

    func testClearingLeavesWhatIsOutsideTheCache() throws {
        let neighbour = base.appendingPathComponent("neighbour.txt")
        try Data("x".utf8).write(to: neighbour)
        try put("a", "1.0.0")
        cache.clear()
        XCTAssertTrue(fm.fileExists(atPath: neighbour.path))
    }
}

/// What the settings pane shows, and what a change tells the open tabs.
@MainActor
final class TypstPackageCacheModelTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-cachemodel-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base.appendingPathComponent("cache/preview/pkg/1.0.0"), withIntermediateDirectories: true)
        try Data(count: 1000).write(to: base.appendingPathComponent("cache/preview/pkg/1.0.0/lib.typ"))
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    private func model() -> TypstPackageCacheModel {
        TypstPackageCacheModel(environment: TypstPackageEnvironment(cacheDirectory: base.appendingPathComponent("cache"),
                                                                    localDirectory: base.appendingPathComponent("mine"), allowsNetwork: true))
    }

    private func notifications(during body: () async -> Void) async -> Int {
        var count = 0
        let token = NotificationCenter.default.addObserver(forName: TypstPackageEnvironment.changedNotification, object: nil, queue: nil) { _ in count += 1 }
        await body()
        NotificationCenter.default.removeObserver(token)
        return count
    }

    func testItReadsTheCache() async {
        let model = model()
        XCTAssertTrue(model.entries.isEmpty)
        await model.reload()
        XCTAssertEqual(model.entries.map(\.spec), ["@preview/pkg:1.0.0"])
        XCTAssertGreaterThan(model.totalBytes, 0)
        XCTAssertFalse(model.isLoading)
    }

    func testRemovingOneUpdatesTheListAndTellsTheTabs() async throws {
        let model = model()
        await model.reload()
        let entry = try XCTUnwrap(model.entries.first)
        let told = await notifications { await model.remove(entry) }
        XCTAssertEqual(told, 1)
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertEqual(model.totalBytes, 0)
    }

    func testClearingUpdatesTheListAndTellsTheTabs() async {
        let model = model()
        await model.reload()
        let told = await notifications { await model.clear() }
        XCTAssertEqual(told, 1)
        XCTAssertTrue(model.entries.isEmpty)
    }

    func testTheLocalFolderIsMadeWhenAskedFor() throws {
        let model = model()
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("mine").path))
        let folder = try XCTUnwrap(model.localFolderToShow())
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("local").path), "the folder Typst reads `@local` from")
    }

    func testWithNoCacheFolderThereIsNothingToDo() async {
        let model = TypstPackageCacheModel(environment: .none)
        await model.reload()
        await model.clear()
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertNil(model.localFolderToShow())
    }
}
