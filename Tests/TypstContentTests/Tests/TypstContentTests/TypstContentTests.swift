import AppKit
import Foundation
import XCTest
@testable import TypstContent

private final class Sandbox {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-typstcontent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try? FileManager.default.removeItem(at: url)
    }
    @discardableResult
    func file(_ name: String, _ text: String) throws -> URL { try file(name, Data(text.utf8)) }
    @discardableResult
    func file(_ name: String, _ data: Data) throws -> URL {
        let target = url.appendingPathComponent(name)
        try data.write(to: target)
        return target
    }
    func read(_ name: String) throws -> Data { try Data(contentsOf: url.appendingPathComponent(name)) }
}

/// The context a quit-time save gets, with what the content did to it recorded.
@MainActor
private final class Harness {
    let manager = TabManager()
    var revealed = 0
    var approved = true
    var ownerAlive = true
    lazy var context = QuitSaveContext(session: TabSession(), owner: { [unowned self] in self.ownerAlive ? self.manager : nil },
                                       reveal: { [unowned self] in self.revealed += 1 })
}

// MARK: - The contract the app declares

@MainActor
final class TabDocumentContractTests: XCTestCase {
    /// The shim protocol these tests compile against must list exactly the requirements of the real one.
    func testTheShimProtocolMatchesTheAppsTabDocument() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Glossa/Managers/TabDocument.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "protocol TabDocument: AnyObject {"))
        let end = try XCTUnwrap(source.range(of: "\n}\n", range: start.upperBound..<source.endIndex))
        let body = String(source[start.upperBound..<end.lowerBound])
        let regex = try NSRegularExpression(pattern: #"^    (?:var|func) ([A-Za-z]+)"#, options: .anchorsMatchLines)
        let range = NSRange(body.startIndex..., in: body)
        let real = Set(regex.matches(in: body, range: range).compactMap { match in
            Range(match.range(at: 1), in: body).map { String(body[$0]) }
        })
        XCTAssertEqual(real, TabDocumentShim.members,
                       "TabDocument changed: update the shim protocol and TabDocumentShim.members in Shims.swift, and TypstContent if needed")
    }

    func testTypstContentIsATabDocument() {
        let content: any TabDocument = TypstContent()
        XCTAssertFalse(content.isDirty)
    }
}

// MARK: - Properties

@MainActor
final class TypstContentPropertyTests: XCTestCase {
    func testAnUntitledPlaceholder() {
        let content = TypstContent()
        XCTAssertFalse(content.hasContent)
        XCTAssertTrue(content.canReplaceWithoutPrompt)
        XCTAssertFalse(content.isDirty)
        XCTAssertTrue(content.needsSaveAs)
        XCTAssertEqual(content.documentTitle, "Untitled")
        XCTAssertTrue(content.canSave)
        XCTAssertTrue(content.canSaveAs)
        XCTAssertNil(content.restoreBookmark)
        XCTAssertFalse(content.hasPendingWrites)
        XCTAssertEqual(content.preview.state, .empty)
    }

    func testEachContentHasItsOwnPreview() {
        XCTAssertFalse(TypstContent().preview === TypstContent().preview)
    }

    func testAnUntitledBufferWithTextIsRealContentAndIsNotReplacedSilently() {
        let content = TypstContent()
        content.buffer.replaceText("= Draft\n")
        XCTAssertTrue(content.hasContent)
        XCTAssertTrue(content.isDirty)
        XCTAssertFalse(content.canReplaceWithoutPrompt)
        XCTAssertTrue(content.needsSaveAs)
        XCTAssertFalse(content.saveSync(), "no file yet: the caller must route to Save As")
    }

    func testAnOpenedFile() throws {
        let box = try Sandbox()
        let url = try box.file("paper.typ", "= Paper\n")
        let content = try TypstContent(contentsOf: url)
        XCTAssertTrue(content.hasContent)
        XCTAssertFalse(content.isDirty)
        XCTAssertFalse(content.needsSaveAs)
        XCTAssertEqual(content.documentTitle, "paper")
        XCTAssertFalse(content.canReplaceWithoutPrompt, "a file-backed tab is never reused silently, even clean")
        XCTAssertEqual(content.buffer.text, "= Paper\n")
        XCTAssertFalse(content.undoAvailability.canUndo)
        XCTAssertTrue(content.undoManager === content.buffer.undo.manager)
    }

    func testAnEmptyFileIsStillAFileBackedTab() throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("empty.typ", ""))
        XCTAssertTrue(content.hasContent)
        XCTAssertFalse(content.canReplaceWithoutPrompt)
    }

    func testOpeningAMissingFileThrows() throws {
        let box = try Sandbox()
        XCTAssertThrowsError(try TypstContent(contentsOf: box.url.appendingPathComponent("nope.typ")))
    }

    func testOpeningBinaryDataThrows() throws {
        let box = try Sandbox()
        let url = try box.file("bin.typ", Data([0x50, 0x4B, 0x00, 0x01]))
        XCTAssertThrowsError(try TypstContent(contentsOf: url)) { XCTAssertEqual($0 as? TypstBuffer.LoadError, .notText) }
    }

    func testANonScopedOpenHasNoRestoreBookmark() throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "x"), isSecurityScoped: false)
        XCTAssertNil(content.restoreBookmark)
        XCTAssertNotNil(content.fileAccess)
    }

    func testTheSnapshotAndResponderHooksAreHarmless() {
        let content = TypstContent()
        content.captureViewSnapshot()
        content.restoreViewSnapshot()
        content.clearSearchSnapshot()
        XCTAssertFalse(content.ownsAnnotationResponder(nil))
        XCTAssertFalse(content.ownsAnnotationResponder(NSTextView()))
    }
}

// MARK: - Saving

@MainActor
final class TypstContentSaveTests: XCTestCase {
    func testSaveSyncWritesAnEditedFile() throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("two\n")
        XCTAssertTrue(content.isDirty)
        XCTAssertTrue(content.saveSync())
        XCTAssertFalse(content.isDirty)
        XCTAssertEqual(try box.read("a.typ"), Data("two\n".utf8))
    }

    func testSaveSyncOnACleanFileWritesNothing() throws {
        let box = try Sandbox()
        let url = try box.file("a.typ", "one\n")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: url.path)
        let content = try TypstContent(contentsOf: url)
        XCTAssertTrue(content.saveSync())
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        XCTAssertEqual(date, Date(timeIntervalSince1970: 1_600_000_000), "the file was not touched")
    }

    func testSaveSyncReportsAFailedWriteAndKeepsTheEdits() throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("two\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: box.url.path)
        XCTAssertFalse(content.saveSync())
        XCTAssertTrue(content.isDirty, "the edits are still there")
        XCTAssertEqual(content.buffer.text, "two\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.url.path)
        XCTAssertEqual(try box.read("a.typ"), Data("one\n".utf8))
    }

    func testSaveAsGivesAnUntitledBufferItsFile() throws {
        let box = try Sandbox()
        let content = TypstContent()
        content.buffer.replaceText("= New\n")
        let target = box.url.appendingPathComponent("new.typ")
        XCTAssertTrue(content.saveAsSync(to: target, isSecurityScoped: false))
        XCTAssertFalse(content.isDirty)
        XCTAssertFalse(content.needsSaveAs)
        XCTAssertEqual(content.documentTitle, "new")
        XCTAssertFalse(content.canReplaceWithoutPrompt)
        XCTAssertEqual(content.fileAccess?.url, target)
        XCTAssertEqual(try box.read("new.typ"), Data("= New\n".utf8))
    }

    func testAFailedSaveAsChangesNothing() throws {
        let box = try Sandbox()
        let original = try box.file("a.typ", "one\n")
        let content = try TypstContent(contentsOf: original)
        content.buffer.replaceText("two\n")
        XCTAssertFalse(content.saveAsSync(to: box.url.appendingPathComponent("missing-folder/b.typ"), isSecurityScoped: false))
        XCTAssertEqual(content.buffer.url, original)
        XCTAssertEqual(content.fileAccess?.url, original)
        XCTAssertTrue(content.isDirty)
        XCTAssertEqual(try box.read("a.typ"), Data("one\n".utf8))
    }

    // MARK: Damaged UTF-8

    private func damagedFile(_ box: Sandbox) throws -> URL {
        try box.file("bad.typ", Data("caffè è ".utf8) + Data([0xFF]) + Data(" così\n".utf8))
    }

    func testAFileWithDamagedBytesIsNeverOverwrittenUntilConfirmed() throws {
        let box = try Sandbox()
        let url = try damagedFile(box)
        let original = try Data(contentsOf: url)
        let content = try TypstContent(contentsOf: url)
        content.buffer.replaceText(content.buffer.text + "more\n")
        XCTAssertTrue(content.isAwaitingOverwriteConfirmation)
        XCTAssertFalse(content.saveSync())
        XCTAssertFalse(content.saveAsSync(to: box.url.appendingPathComponent("copy.typ"), isSecurityScoped: false))
        XCTAssertEqual(try Data(contentsOf: url), original, "the damaged file is untouched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: box.url.appendingPathComponent("copy.typ").path))

        content.confirmOverwriteOfDamagedBytes()
        XCTAssertFalse(content.isAwaitingOverwriteConfirmation)
        XCTAssertTrue(content.saveSync())
        XCTAssertNotNil(String(data: try Data(contentsOf: url), encoding: .utf8))
    }

    // MARK: The quit-time save

    func testTheQuitSaveWritesOffTheMainActor() async throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("two\n")
        let harness = Harness()
        let saved = await content.saveForQuitInBackground(context: harness.context, whileApproved: { harness.approved })
        XCTAssertTrue(saved)
        XCTAssertFalse(content.isDirty)
        XCTAssertEqual(try box.read("a.typ"), Data("two\n".utf8))
        XCTAssertEqual(harness.revealed, 0)
        XCTAssertEqual(harness.manager.toasts, [])
    }

    func testTheQuitSaveOfACleanFileIsTrueAndWritesNothing() async throws {
        let box = try Sandbox()
        let url = try box.file("a.typ", "one\n")
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        let content = try TypstContent(contentsOf: url)
        let harness = Harness()
        let saved = await content.saveForQuitInBackground(context: harness.context, whileApproved: { true })
        XCTAssertTrue(saved)
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        XCTAssertEqual(date, old, "a clean file is not rewritten at quit")
    }

    func testTheQuitSaveStopsWhenApprovalIsWithdrawn() async throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("two\n")
        let harness = Harness()
        harness.approved = false
        let saved = await content.saveForQuitInBackground(context: harness.context, whileApproved: { harness.approved })
        XCTAssertFalse(saved)
        XCTAssertTrue(content.isDirty)
        XCTAssertEqual(try box.read("a.typ"), Data("one\n".utf8))
    }

    func testTheQuitSaveNeedsAnOwnerAndAFile() async throws {
        let box = try Sandbox()
        let harness = Harness()
        let untitled = TypstContent()
        untitled.buffer.replaceText("text")
        let savedUntitled = await untitled.saveForQuitInBackground(context: harness.context, whileApproved: { true })
        XCTAssertFalse(savedUntitled, "untitled: the host routes to Save As")

        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("two\n")
        harness.ownerAlive = false
        let savedOrphan = await content.saveForQuitInBackground(context: harness.context, whileApproved: { true })
        XCTAssertFalse(savedOrphan)
        XCTAssertEqual(try box.read("a.typ"), Data("one\n".utf8))
    }

    func testTheQuitSaveRefusesAFileAwaitingTheOverwriteConfirmation() async throws {
        let box = try Sandbox()
        let url = try damagedFile(box)
        let original = try Data(contentsOf: url)
        let content = try TypstContent(contentsOf: url)
        content.buffer.replaceText(content.buffer.text + "more\n")
        let harness = Harness()
        let saved = await content.saveForQuitInBackground(context: harness.context, whileApproved: { true })
        XCTAssertFalse(saved)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testAFailedQuitSaveRevealsTheTabAndSaysWhy() async throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("two\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: box.url.path)
        let harness = Harness()
        let saved = await content.saveForQuitInBackground(context: harness.context, whileApproved: { true })
        XCTAssertFalse(saved)
        XCTAssertTrue(content.isDirty)
        XCTAssertEqual(harness.revealed, 1)
        XCTAssertEqual(harness.manager.toasts.count, 1)
        XCTAssertTrue(harness.manager.toasts[0].hasPrefix("Save failed."), harness.manager.toasts[0])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.url.path)
    }

    func testTextTypedDuringTheQuitSaveKeepsTheBufferDirty() async throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("two\n")
        let harness = Harness()
        let saving = Task { await content.saveForQuitInBackground(context: harness.context, whileApproved: { true }) }
        await Task.yield()                                     // the save task takes its plan, then waits on the write
        content.buffer.replaceText("three\n")                  // the user keeps typing while the write runs
        let saved = await saving.value
        XCTAssertFalse(saved, "the buffer is not clean: it holds text newer than what was written")
        XCTAssertTrue(content.isDirty)
        XCTAssertEqual(content.buffer.text, "three\n")
    }

    // MARK: Teardown

    func testCleanupReleasesTheFileAccessAndKeepsTheText() throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("edited\n")
        content.cleanup()
        content.cleanup()                                   // idempotent
        XCTAssertNil(content.fileAccess)
        XCTAssertNil(content.restoreBookmark)
        XCTAssertEqual(content.buffer.text, "edited\n")
    }

    func testPendingWritesAreNeverOutstandingBecauseSavesAreSynchronous() async throws {
        let box = try Sandbox()
        let content = try TypstContent(contentsOf: try box.file("a.typ", "one\n"))
        content.buffer.replaceText("two\n")
        content.saveSync()
        XCTAssertFalse(content.hasPendingWrites)
        content.finishPendingWrites()
        await content.finishPendingWritesInBackground()
    }
}
