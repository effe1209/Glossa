import Foundation
import XCTest
@testable import TypstWorkspace

private final class MemoryStorage: TypstWorkspaceStorage {
    var values: [String: Data] = [:]
    var writes = 0
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) {
        writes += 1
        values[key] = data
    }
}

/// T6.3: what a project folder remembers between launches.
final class TypstWorkspaceStoreTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var storage = MemoryStorage()

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-ws-store-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        storage = MemoryStorage()
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    private func folder(_ name: String) throws -> URL {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func store(capacity: Int = TypstWorkspaceStore.capacity) -> TypstWorkspaceStore {
        TypstWorkspaceStore(storage: storage, capacity: capacity)
    }

    private func put(_ json: String) { storage.values[TypstWorkspaceStore.key] = Data(json.utf8) }

    // MARK: The basics

    func testAFreshStoreIsEmptyAndWritesNothing() throws {
        let store = store()
        XCTAssertEqual(store.health, .fresh)
        XCTAssertNil(store.record(for: try folder("a")))
        XCTAssertTrue(store.projects().isEmpty)
        XCTAssertEqual(storage.writes, 0)
    }

    func testWhatIsRememberedComesBackInTheNextLaunch() throws {
        let book = try folder("book")
        let state = TypstWorkspaceRecord.FileState(cursorOffset: 42, previewPage: 3, previewX: 10.5, previewY: 99, previewScale: 1.25, previewIsAutoScaling: false)
        store().update(book) {
            $0.bookmark = Data([1, 2, 3])
            $0.mainFile = "main.typ"
            $0.openFiles = ["main.typ", "chapters/a.typ"]
            $0.activeFile = "chapters/a.typ"
            $0.files["chapters/a.typ"] = state
            $0.layout = "split"
            $0.sourceFraction = 0.42
            $0.explorerWidth = 210
            $0.explorerIsVisible = true
        }
        let next = self.store()
        XCTAssertEqual(next.health, .ok)
        let record = try XCTUnwrap(next.record(for: book))
        XCTAssertEqual(record.bookmark, Data([1, 2, 3]))
        XCTAssertEqual(record.mainFile, "main.typ")
        XCTAssertEqual(record.openFiles, ["main.typ", "chapters/a.typ"])
        XCTAssertEqual(record.activeFile, "chapters/a.typ")
        XCTAssertEqual(record.files["chapters/a.typ"], state)
        XCTAssertEqual(record.layout, "split")
        XCTAssertEqual(record.sourceFraction, 0.42)
        XCTAssertEqual(record.explorerWidth, 210)
        XCTAssertEqual(record.explorerIsVisible, true)
    }

    func testChangingOneThingKeepsTheRest() throws {
        let book = try folder("book")
        let store = store()
        store.update(book) { $0.mainFile = "main.typ"; $0.files["a.typ"] = .init(cursorOffset: 5) }
        store.update(book) { $0.activeFile = "a.typ" }
        let record = try XCTUnwrap(store.record(for: book))
        XCTAssertEqual(record.mainFile, "main.typ")
        XCTAssertEqual(record.files["a.typ"]?.cursorOffset, 5)
        XCTAssertEqual(record.activeFile, "a.typ")
    }

    func testProjectsDoNotMixAndCanBeForgotten() throws {
        let a = try folder("a"), b = try folder("b")
        let store = store()
        store.update(a) { $0.mainFile = "a.typ" }
        store.update(b) { $0.mainFile = "b.typ" }
        XCTAssertEqual(store.record(for: a)?.mainFile, "a.typ")
        XCTAssertEqual(store.record(for: b)?.mainFile, "b.typ")
        store.remove(a)
        XCTAssertNil(store.record(for: a))
        XCTAssertEqual(self.store().record(for: b)?.mainFile, "b.typ", "forgotten for the next launch too")
        XCTAssertNil(self.store().record(for: a))
        let writes = storage.writes
        store.remove(a)
        XCTAssertEqual(storage.writes, writes, "forgetting what is not there writes nothing")
    }

    // MARK: The key

    func testTheSameFolderReachedByALinkOrWithADotIsOneProject() throws {
        let book = try folder("book")
        let alias = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: book)
        let store = store()
        store.update(book) { $0.mainFile = "main.typ" }
        XCTAssertEqual(store.record(for: alias)?.mainFile, "main.typ")
        XCTAssertEqual(store.record(for: book.appendingPathComponent("sub/..")).map { $0.mainFile }, "main.typ")
        store.update(alias) { $0.activeFile = "x.typ" }
        XCTAssertEqual(store.projects().count, 1)
    }

    func testAFolderThatNoLongerExistsKeepsItsRecordUnderItsPath() throws {
        let gone = try folder("gone")
        let store = store()
        store.update(gone) { $0.mainFile = "main.typ" }
        try fm.removeItem(at: gone)
        XCTAssertEqual(self.store().record(for: gone)?.mainFile, "main.typ")
    }

    // MARK: The hundred used last

    func testOnlyTheMostRecentlyUsedAreKept() throws {
        let store = store(capacity: 3)
        let folders = try (1...4).map { try folder("p\($0)") }
        for (index, url) in folders.enumerated() {
            store.update(url, now: Date(timeIntervalSince1970: Double(index))) { $0.mainFile = "m\(index).typ" }
        }
        XCTAssertNil(store.record(for: folders[0]), "the oldest is gone")
        XCTAssertNotNil(store.record(for: folders[1]))
        XCTAssertEqual(self.store(capacity: 3).projects().count, 3)
    }

    func testUsingAProjectAgainSavesItFromBeingForgotten() throws {
        let store = store(capacity: 3)
        let folders = try (1...4).map { try folder("p\($0)") }
        store.update(folders[0]) { _ in }
        store.update(folders[1]) { _ in }
        store.update(folders[2]) { _ in }
        store.update(folders[0]) { $0.activeFile = "again.typ" }
        store.update(folders[3]) { _ in }
        XCTAssertNotNil(store.record(for: folders[0]), "used again, so not the oldest")
        XCTAssertNil(store.record(for: folders[1]), "this was")
    }

    func testProjectsComeMostRecentFirstWithTheirTime() throws {
        let store = store()
        let a = try folder("a"), b = try folder("b")
        store.update(a, now: Date(timeIntervalSince1970: 100)) { _ in }
        store.update(b, now: Date(timeIntervalSince1970: 200)) { _ in }
        let list = store.projects()
        XCTAssertEqual(list.map(\.path), [TypstWorkspaceStore.key(for: b), TypstWorkspaceStore.key(for: a)])
        XCTAssertEqual(list.map(\.record.lastOpened), [Date(timeIntervalSince1970: 200), Date(timeIntervalSince1970: 100)])
    }

    func testUsingAProjectAgainUpdatesItsTime() throws {
        let store = store()
        let a = try folder("a")
        store.update(a, now: Date(timeIntervalSince1970: 100)) { _ in }
        store.update(a, now: Date(timeIntervalSince1970: 500)) { $0.activeFile = "x.typ" }
        XCTAssertEqual(store.record(for: a)?.lastOpened, Date(timeIntervalSince1970: 500))
    }

    func testTheDocumentSaysItsVersion() throws {
        store().update(try folder("a")) { _ in }
        let json = try XCTUnwrap(storage.values[TypstWorkspaceStore.key].flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertTrue(json.contains("\"version\":1"), json)
    }

    // MARK: Old and new documents

    func testADocumentFromAnOlderBuildWithFewerFieldsReadsWithTheRestEmpty() throws {
        let book = try folder("book")
        put("""
        {"version":1,"entries":[{"path":"\(TypstWorkspaceStore.key(for: book))","record":{"mainFile":"main.typ","openFiles":["main.typ"]}}]}
        """)
        let store = store()
        XCTAssertEqual(store.health, .ok)
        let record = try XCTUnwrap(store.record(for: book))
        XCTAssertEqual(record.mainFile, "main.typ")
        XCTAssertEqual(record.openFiles, ["main.typ"])
        XCTAssertNil(record.activeFile)
        XCTAssertEqual(record.files, [:])
        XCTAssertNil(record.bookmark)
        XCTAssertNil(record.layout)
        XCTAssertEqual(record.lastOpened, Date(timeIntervalSince1970: 0))
    }

    func testADocumentWithFieldsThisBuildDoesNotKnowIsReadAndTheyAreIgnored() throws {
        let book = try folder("book")
        put("""
        {"version":1,"flavour":"new","entries":[{"path":"\(TypstWorkspaceStore.key(for: book))","extra":1,
        "record":{"mainFile":"main.typ","openFiles":[],"files":{"a.typ":{"cursorOffset":7,"futureThing":[1,2]}},"lastOpened":5,"brandNew":{"x":1}}}]}
        """)
        let store = store()
        XCTAssertEqual(store.health, .ok)
        XCTAssertEqual(store.record(for: book)?.files["a.typ"]?.cursorOffset, 7)
        XCTAssertEqual(store.record(for: book)?.lastOpened, Date(timeIntervalSince1970: 5))
    }

    func testADocumentOfANewerVersionIsReadAndNeverWrittenOver() throws {
        let book = try folder("book")
        let json = """
        {"version":2,"entries":[{"path":"\(TypstWorkspaceStore.key(for: book))","record":{"mainFile":"main.typ"}}],"more":true}
        """
        put(json)
        let before = storage.values[TypstWorkspaceStore.key]
        let store = store()
        XCTAssertEqual(store.health, .newer)
        XCTAssertEqual(store.record(for: book)?.mainFile, "main.typ", "still usable in this launch")
        store.update(book) { $0.activeFile = "x.typ" }
        XCTAssertEqual(store.record(for: book)?.activeFile, "x.typ", "and still changes in memory")
        XCTAssertEqual(storage.values[TypstWorkspaceStore.key], before, "the newer document on disk is untouched")
        XCTAssertEqual(storage.writes, 0)
    }

    func testANewerDocumentThisBuildCannotDecodeIsStillNotOverwritten() throws {
        put(#"{"version":9,"entries":"a different shape"}"#)
        let before = storage.values[TypstWorkspaceStore.key]
        let store = store()
        XCTAssertEqual(store.health, .newer)
        store.update(try folder("a")) { $0.mainFile = "m.typ" }
        XCTAssertEqual(storage.values[TypstWorkspaceStore.key], before)
    }

    func testADocumentThatCannotBeReadIsKeptApartAndTheStoreStartsEmpty() throws {
        let garbage = "not json at all {{{"
        put(garbage)
        let book = try folder("book")
        let store = store()
        XCTAssertEqual(store.health, .unreadable)
        XCTAssertTrue(store.projects().isEmpty)
        XCTAssertEqual(storage.values[TypstWorkspaceStore.unreadableKey], Data(garbage.utf8), "kept, in case it can be mended")
        store.update(book) { $0.mainFile = "main.typ" }
        XCTAssertEqual(self.store().record(for: book)?.mainFile, "main.typ", "works from then on")
        XCTAssertEqual(storage.values[TypstWorkspaceStore.unreadableKey], Data(garbage.utf8))
    }

    func testJSONOfTheWrongShapeIsUnreadable() {
        for json in ["[]", "{}", #"{"version":1}"#, #"{"version":1,"entries":[{"path":5}]}"#, #"{"version":"one","entries":[]}"#] {
            storage = MemoryStorage()
            put(json)
            XCTAssertEqual(store().health, .unreadable, json)
        }
    }

    func testAnEmptyButValidDocumentIsFine() {
        put(#"{"version":1,"entries":[]}"#)
        XCTAssertEqual(store().health, .ok)
    }

    // MARK: Storage

    func testItWorksOnUserDefaults() throws {
        let suite = "glossa.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = try folder("book")
        TypstWorkspaceStore(storage: defaults).update(book) { $0.mainFile = "main.typ" }
        XCTAssertEqual(TypstWorkspaceStore(storage: defaults).record(for: book)?.mainFile, "main.typ")
        XCTAssertNotNil(defaults.data(forKey: "glossa.typst.workspaces.v1"))
    }

    func testTheKeyIsTheDocumentedOne() {
        XCTAssertEqual(TypstWorkspaceStore.key, "glossa.typst.workspaces.v1")
        XCTAssertEqual(TypstWorkspaceStore.capacity, 100)
    }

    func testFromManyThreadsNothingIsLost() throws {
        let store = store()
        let folders = try (0..<20).map { try folder("t\($0)") }
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            store.update(folders[index % 20]) { $0.files["f\(index)"] = .init(cursorOffset: index) }
        }
        XCTAssertEqual(store.projects().count, 20)
        let total = store.projects().reduce(0) { $0 + $1.record.files.count }
        XCTAssertEqual(total, 200)
        XCTAssertEqual(self.store().projects().count, 20, "and what was saved reads back")
    }
}
