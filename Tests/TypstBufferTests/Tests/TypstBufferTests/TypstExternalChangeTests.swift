import Foundation
import XCTest
@testable import TypstBuffer

/// T4.7: what the buffer decides when its file changes outside Glossa.
@MainActor
final class TypstExternalChangeTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-ext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func make(_ text: String = "one") throws -> (TypstBuffer, URL) {
        let url = dir.appendingPathComponent("a.typ")
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: url.path)
        return (try TypstBuffer(contentsOf: url), url)
    }
    private func external(_ url: URL, _ text: String, at t: TimeInterval) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: t)], ofItemAtPath: url.path)
    }
    private func decide(_ b: TypstBuffer) -> TypstBuffer.DiskDisposition {
        let probe = b.diskProbe()!
        return b.disposition(of: TypstBuffer.observe(probe), for: probe)
    }

    func testUntouchedFileDecidesNothing() throws {
        let (b, _) = try make()
        guard case .none = decide(b) else { return XCTFail() }
    }

    func testCleanBufferReloads() throws {
        let (b, url) = try make()
        try external(url, "two", at: 2_000)
        guard case .reload(let l) = decide(b) else { return XCTFail() }
        b.reload(from: l)
        XCTAssertEqual(b.text, "two"); XCTAssertFalse(b.isDirty)
        guard case .none = decide(b) else { return XCTFail("asks again after reload") }
    }

    func testDirtyBufferConflicts() throws {
        let (b, url) = try make()
        b.replaceText("mine")
        try external(url, "two", at: 2_000)
        guard case .conflict = decide(b) else { return XCTFail() }
    }

    func testTouchOnlyIsAcknowledged() throws {
        let (b, url) = try make()
        b.replaceText("mine")
        try external(url, "one", at: 2_000)
        guard case .acknowledge(let d) = decide(b) else { return XCTFail() }
        b.acknowledgeDisk(date: d)
        XCTAssertEqual(b.text, "mine")
        guard case .none = decide(b) else { return XCTFail() }
    }

    func testKeepMineStopsAsking() throws {
        let (b, url) = try make()
        b.replaceText("mine")
        try external(url, "two", at: 2_000)
        guard case .conflict(let l) = decide(b) else { return XCTFail() }
        b.acknowledgeDisk(date: l.modificationDate)
        XCTAssertEqual(b.text, "mine"); XCTAssertTrue(b.isDirty)
        guard case .none = decide(b) else { return XCTFail() }
    }

    func testStaleObservationAfterSaveIsIgnored() throws {
        let (b, url) = try make()
        try external(url, "two", at: 2_000)
        let probe = b.diskProbe()!
        let observation = TypstBuffer.observe(probe)
        b.replaceText("saved here")
        try b.save()
        guard case .none = b.disposition(of: observation, for: probe) else { return XCTFail() }
    }

    func testReloadClearsUndo() throws {
        let (b, url) = try make()
        b.undo.manager.registerUndo(withTarget: b) { _ in }
        XCTAssertTrue(b.undo.manager.canUndo)
        try external(url, "two", at: 2_000)
        guard case .reload(let l) = decide(b) else { return XCTFail() }
        b.reload(from: l)
        XCTAssertFalse(b.undo.manager.canUndo)
    }

    func testMissingThenSaveWritesBack() throws {
        let (b, url) = try make()
        try FileManager.default.removeItem(at: url)
        guard case .missing = decide(b) else { return XCTFail() }
        b.keepAfterMissingFile()
        XCTAssertTrue(b.isDirty)
        guard case .none = decide(b) else { return XCTFail("asks again while kept") }
        try b.save()
        XCTAssertFalse(b.isDirty)
        XCTAssertEqual(try String(contentsOf: url), "one")
    }

    func testUntitledHasNoProbe() {
        XCTAssertNil(TypstBuffer().diskProbe())
    }
}
