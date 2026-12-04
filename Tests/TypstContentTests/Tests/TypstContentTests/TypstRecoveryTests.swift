import XCTest
@testable import TypstContent

private func tempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("typst-recovery-\(UUID().uuidString)", isDirectory: true)
    return url
}

private func makeRecord(_ id: UUID = UUID(), text: String = "= Title\n", title: String = "Untitled",
                    original: URL? = nil, at date: Date = Date()) -> TypstRecoveryStore.Record {
    TypstRecoveryStore.Record(id: id, title: title, originalURL: original, workspaceRoot: nil, text: text, updatedAt: date)
}

final class TypstRecoveryStoreTests: XCTestCase {
    func testACheckpointCanBeLoadedByAnotherStore() async {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let writer = TypstRecoveryStore(directory: dir)
        writer.checkpoint(makeRecord(id, text: "#let x = 😀\n", title: "Draft", original: URL(fileURLWithPath: "/tmp/a.typ")))
        writer.flush()
        // As after a kill: a new store over the same folder.
        let loaded = await TypstRecoveryStore(directory: dir).load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, id)
        XCTAssertEqual(loaded.first?.text, "#let x = 😀\n")
        XCTAssertEqual(loaded.first?.title, "Draft")
        XCTAssertEqual(loaded.first?.originalURL, URL(fileURLWithPath: "/tmp/a.typ"))
    }

    func testFilesAreOwnerOnly() throws {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let store = TypstRecoveryStore(directory: dir)
        store.checkpoint(makeRecord(id)); store.flush()
        let file = dir.appendingPathComponent(id.uuidString + ".json")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int), 0o600)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int), 0o700)
    }

    func testTheNewestCheckpointWins() async {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID(); let store = TypstRecoveryStore(directory: dir)
        for n in 1...20 { store.checkpoint(makeRecord(id, text: "version \(n)")) }
        store.flush()
        let loaded = await store.load()
        XCTAssertEqual(loaded.map(\.text), ["version 20"])
    }

    func testARemovalQueuedBehindACheckpointWins() async {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID(); let store = TypstRecoveryStore(directory: dir)
        store.checkpoint(makeRecord(id)); store.remove(id); store.flush()
        let loaded = await store.load()
        XCTAssertTrue(loaded.isEmpty)
    }

    func testALaterEditAfterARemovalWritesAgain() async {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID(); let store = TypstRecoveryStore(directory: dir)
        store.checkpoint(makeRecord(id, text: "one")); store.flush()
        store.remove(id); store.flush()
        store.checkpoint(makeRecord(id, text: "two")); store.flush()
        let loaded = await store.load()
        XCTAssertEqual(loaded.map(\.text), ["two"])
    }

    func testLoadIsOldestFirstAndIgnoresStrangers() async throws {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = TypstRecoveryStore(directory: dir)
        let older = makeRecord(text: "older", at: Date(timeIntervalSince1970: 100))
        let newer = makeRecord(text: "newer", at: Date(timeIntervalSince1970: 200))
        store.checkpoint(newer); store.checkpoint(older); store.flush()
        try "not json".write(to: dir.appendingPathComponent("junk.json"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        // A valid record under another record's name is not trusted.
        try JSONEncoder().encode(makeRecord(text: "misnamed")).write(to: dir.appendingPathComponent(UUID().uuidString + ".json"))
        let loaded = await store.load()
        XCTAssertEqual(loaded.map(\.text), ["older", "newer"])
    }

    func testAMissingFolderLoadsNothing() async {
        let loaded = await TypstRecoveryStore(directory: tempDirectory()).load()
        XCTAssertTrue(loaded.isEmpty)
    }

    func testTheTypstFolderBelowTheMarkdownOnesIsNotSeenByAFlatReader() async throws {
        // What `MarkdownRecoveryStore.load()` does: read the `.json` files at the first level only.
        let root = tempDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let typst = TypstRecoveryStore(directory: root.appendingPathComponent("Typst"))
        typst.checkpoint(makeRecord()); typst.flush()
        let flat = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.pathExtension == "json" }
        XCTAssertTrue(flat.isEmpty)
    }

    func testAnUnwritableFolderReportsAndDoesNotCrash() {
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("typst-blocker-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: blocker.path, contents: Data())     // a file where the folder should be
        defer { try? FileManager.default.removeItem(at: blocker) }
        let store = TypstRecoveryStore(directory: blocker.appendingPathComponent("Typst"))
        let reported = expectation(description: "failure reported")
        store.checkpoint(makeRecord()) { message in
            XCTAssertTrue(message.contains("recovery copy"))
            reported.fulfill()
        }
        wait(for: [reported], timeout: 3)
    }
}

@MainActor
final class TypstRecoverySessionTests: XCTestCase {
    private func files(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }
    }

    private func eventually(_ timeout: Double = 3, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    func testACleanBufferLeavesNoCopy() async {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = TypstRecoveryStore(directory: dir)
        let content = TypstContent()
        content.startRecovery(store: store, interval: .milliseconds(30))
        try? await Task.sleep(for: .milliseconds(150))
        store.flush()
        XCTAssertTrue(files(dir).isEmpty)
        content.cleanup()
    }

    func testUnsavedTextIsCheckpointedAndASaveRemovesTheCopy() async throws {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString).typ")
        try "old\n".write(to: target, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: target) }
        let store = TypstRecoveryStore(directory: dir)
        let content = try TypstContent(contentsOf: target)
        content.startRecovery(store: store, interval: .milliseconds(30))
        content.buffer.replaceText("new text\n")
        let appeared = await eventually { store.flush(); return !files(dir).isEmpty }
        XCTAssertTrue(appeared, "the unsaved text is checkpointed")
        let copies = await store.load()
        XCTAssertEqual(copies.first?.text, "new text\n")
        XCTAssertEqual(copies.first?.originalURL, target)
        XCTAssertEqual(copies.first?.title, target.deletingPathExtension().lastPathComponent)

        XCTAssertTrue(content.saveSync())
        let gone = await eventually { store.flush(); return files(dir).isEmpty }
        XCTAssertTrue(gone, "saving removes the copy")
        content.cleanup()
    }

    func testClosingTheTabRemovesTheCopyForGood() async {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = TypstRecoveryStore(directory: dir)
        let content = TypstContent()
        content.startRecovery(store: store, interval: .milliseconds(30))
        content.buffer.replaceText("draft")
        _ = await eventually { store.flush(); return !files(dir).isEmpty }
        content.cleanup()
        store.flush()
        XCTAssertTrue(files(dir).isEmpty)
        content.buffer.replaceText("draft, edited after the close")
        try? await Task.sleep(for: .milliseconds(150))
        store.flush()
        XCTAssertTrue(files(dir).isEmpty, "a retired session writes nothing more")
    }

    func testASaveRemovesTheCopyAtOnceNotAtTheNextTick() async throws {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString).typ")
        try "old\n".write(to: target, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: target) }
        let store = TypstRecoveryStore(directory: dir)
        let content = try TypstContent(contentsOf: target)
        content.startRecovery(store: store, interval: .seconds(60))     // the timer never fires here
        content.buffer.replaceText("new\n")
        content.recoverySession?.checkpoint()
        store.flush()
        XCTAssertEqual(files(dir).count, 1)
        XCTAssertTrue(content.saveSync())
        store.flush()
        XCTAssertTrue(files(dir).isEmpty, "a crash right after a save must not bring the old draft back")
        content.cleanup()
    }

    func testARetiredSessionNeverWritesAgain() {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = TypstRecoveryStore(directory: dir)
        let content = TypstContent()
        content.startRecovery(store: store, interval: .seconds(60))
        content.buffer.replaceText("draft")
        content.cleanup()
        content.recoverySession?.checkpoint()
        store.flush()
        XCTAssertTrue(files(dir).isEmpty)
    }

    func testEditsAreCheckpointedAgainAndOnlyOneFileExists() async {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = TypstRecoveryStore(directory: dir)
        let content = TypstContent()
        content.startRecovery(store: store, interval: .milliseconds(30))
        content.buffer.replaceText("one")
        _ = await eventually { store.flush(); return !files(dir).isEmpty }
        content.buffer.replaceText("two")
        let updated = await eventually { store.flush(); return (store.snapshotTexts(in: dir) == ["two"]) }
        XCTAssertTrue(updated)
        XCTAssertEqual(files(dir).count, 1)
        content.cleanup()
    }

    func testARecoveredCopyIsAdoptedAndRemovedOnSave() async throws {
        let dir = tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = TypstRecoveryStore(directory: dir)
        let old = makeRecord(text: "recovered text", title: "Notes")
        store.checkpoint(old); store.flush()

        let content = TypstContent()
        content.startRecovery(store: store, interval: .milliseconds(30))
        content.buffer.replaceText(old.text)
        content.recoverySession?.adopt(old)
        _ = await eventually { store.flush(); return !files(dir).isEmpty }
        XCTAssertEqual(files(dir), [old.id.uuidString + ".json"], "the adopted copy keeps its file; no second one")

        // The buffer becomes clean (as after a Save As): the copy goes.
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("adopt-\(UUID().uuidString).typ")
        defer { try? FileManager.default.removeItem(at: target) }
        XCTAssertTrue(content.saveAsSync(to: target, isSecurityScoped: false))
        let gone = await eventually { store.flush(); return files(dir).isEmpty }
        XCTAssertTrue(gone)
        content.cleanup()
    }

    func testStartingTwiceKeepsOneSession() {
        let content = TypstContent()
        let store = TypstRecoveryStore(directory: tempDirectory())
        content.startRecovery(store: store)
        let first = content.recoverySession
        content.startRecovery(store: store)
        XCTAssertTrue(content.recoverySession === first)
        content.cleanup()
    }
}

private extension TypstRecoveryStore {
    /// The texts of the copies in `dir`, read straight from the files.
    func snapshotTexts(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Record.self, from: Data(contentsOf: $0)).text }
    }
}
