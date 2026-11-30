import Foundation
import XCTest
@testable import TypstBuffer

/// A temporary folder removed (and made writable again) when the test ends.
private final class Sandbox {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("glossa-typstbuffer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        try? FileManager.default.removeItem(at: url)
    }
    func file(_ name: String, _ data: Data? = nil) throws -> URL {
        let target = url.appendingPathComponent(name)
        if let data { try data.write(to: target) }
        return target
    }
    var contents: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
}

private func bytes(_ values: [UInt8]) -> Data { Data(values) }
private func utf8(_ string: String) -> Data { Data(string.utf8) }

// MARK: - Encoding round trips

@MainActor
final class TypstBufferRoundTripTests: XCTestCase {
    /// Opens `original`, saves it unchanged to a new file and returns the bytes written.
    private func roundTrip(_ original: Data, name: String = "doc.typ") throws -> (written: Data, buffer: TypstBuffer) {
        let box = try Sandbox()
        let source = try box.file(name, original)
        let buffer = try TypstBuffer(contentsOf: source)
        XCTAssertFalse(buffer.isDirty)
        try buffer.save()
        return (try Data(contentsOf: source), buffer)
    }

    func testFilesComeBackByteForByte() throws {
        let typst = "#set page(width: 10cm)\n= Titolo — è così\n#lorem(20)\n"
        let samples: [(String, Data)] = [
            ("utf-8, LF", utf8(typst)),
            ("utf-8, CRLF", utf8(typst.replacingOccurrences(of: "\n", with: "\r\n"))),
            ("utf-8, old Mac CR", utf8(typst.replacingOccurrences(of: "\n", with: "\r"))),
            ("utf-8 with a byte-order mark", bytes([0xEF, 0xBB, 0xBF]) + utf8(typst)),
            ("utf-8 with a BOM and CRLF", bytes([0xEF, 0xBB, 0xBF]) + utf8(typst.replacingOccurrences(of: "\n", with: "\r\n"))),
            ("mixed line endings", utf8("a\r\nb\nc\rd\r\ne\n")),
            ("no final newline", utf8("= no newline at the end")),
            ("empty", Data()),
            ("only a newline", utf8("\n")),
            ("emoji and combining marks", utf8("😀 e\u{301} 🇮🇹 日本語\n")),
            ("CP1252", bytes(Array("Preis: 5 ".utf8) + [0x80] + Array(" – café, naïve\n".utf8.filter { $0 < 0x80 }) + [0xE9, 0x0A])),
            ("ISO-8859-1 style bytes", bytes([0x63, 0x61, 0x66, 0xE9, 0x20, 0xFC, 0x62, 0x65, 0x72, 0x0A])),
            ("CP1252 with CRLF", bytes([0x63, 0x61, 0x66, 0xE9, 0x0D, 0x0A, 0x80, 0x0D, 0x0A])),
            ("MacRoman only bytes", bytes([0x8E, 0x20, 0x81, 0x20, 0xA5, 0x0A])),
        ]
        for (name, data) in samples {
            let result = try roundTrip(data)
            XCTAssertEqual(result.written, data, "\(name): the file changed on a load and save with no edit")
            XCTAssertFalse(result.buffer.isDirty, name)
            XCTAssertFalse(result.buffer.encodingWasDowngraded, name)
        }
    }

    func testTheTextIsNormalizedToLineFeedsInMemory() throws {
        let (_, buffer) = try roundTrip(utf8("a\r\nb\rc\nd"))
        XCTAssertEqual(buffer.text, "a\nb\nc\nd")
    }

    func testAnEditedFileKeepsItsEncodingAndLineEndings() throws {
        let box = try Sandbox()
        let source = try box.file("a.typ", bytes([0xEF, 0xBB, 0xBF]) + utf8("one\r\ntwo\r\n"))
        let buffer = try TypstBuffer(contentsOf: source)
        buffer.replaceText("one\ntwo\nthree\n")
        XCTAssertTrue(buffer.isDirty)
        try buffer.save()
        XCTAssertEqual(try Data(contentsOf: source), bytes([0xEF, 0xBB, 0xBF]) + utf8("one\r\ntwo\r\nthree\r\n"))
    }

    func testA8BitFileEditedWithAnEmojiIsSavedAsUTF8AndTheNoteIsSet() throws {
        let box = try Sandbox()
        let source = try box.file("a.typ", bytes([0x63, 0x61, 0x66, 0xE9, 0x0A]))   // "café\n" in Latin-1
        let buffer = try TypstBuffer(contentsOf: source)
        XCTAssertEqual(buffer.text, "café\n")
        buffer.replaceText("café 😀\n")
        let result = try buffer.save()
        XCTAssertTrue(result.downgradedToUTF8)
        XCTAssertTrue(buffer.encodingWasDowngraded)
        XCTAssertEqual(try Data(contentsOf: source), utf8("café 😀\n"))
        // Opened again it is plain UTF-8, so a later save is faithful.
        let again = try TypstBuffer(contentsOf: source)
        XCTAssertEqual(again.text, "café 😀\n")
    }

    func testUTF16SourcesAreReadAndSavedAsUTF8WithTheNoteSet() throws {
        for (name, encoding, bom) in [("LE", String.Encoding.utf16LittleEndian, [0xFF, 0xFE] as [UInt8]), ("BE", .utf16BigEndian, [0xFE, 0xFF])] {
            let box = try Sandbox()
            let body = "= Titolo\r\ntesto è\r\n".data(using: encoding)!
            let source = try box.file("a.typ", bytes(bom) + body)
            let buffer = try TypstBuffer(contentsOf: source)
            XCTAssertEqual(buffer.text, "= Titolo\ntesto è\n", name)
            try buffer.save()
            XCTAssertTrue(buffer.encodingWasDowngraded, name)
            XCTAssertEqual(try Data(contentsOf: source), utf8("= Titolo\r\ntesto è\r\n"), "\(name): UTF-8, no BOM, line endings kept")
        }
    }

    func testDamagedUTF8IsReadWithReplacementCharactersAndTheSaveNeedsConfirmation() throws {
        let box = try Sandbox()
        let damaged = utf8("caffè è ") + bytes([0xFF]) + utf8(" così\n")
        let source = try box.file("a.typ", damaged)
        let buffer = try TypstBuffer(contentsOf: source)
        XCTAssertTrue(buffer.needsOverwriteConfirmation)
        XCTAssertTrue(buffer.text.contains("\u{FFFD}"))
        try buffer.save()
        XCTAssertFalse(buffer.needsOverwriteConfirmation, "what was written is valid UTF-8")
        XCTAssertNotNil(String(data: try Data(contentsOf: source), encoding: .utf8))
    }

    func testBinaryDataIsRefusedNotCorrupted() throws {
        let box = try Sandbox()
        let source = try box.file("a.typ", bytes([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00, 0x01]))
        XCTAssertThrowsError(try TypstBuffer(contentsOf: source)) { XCTAssertEqual($0 as? TypstBuffer.LoadError, .notText) }
        XCTAssertEqual(try Data(contentsOf: source), bytes([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00, 0x01]))
    }

    func testAMissingFileThrowsTheFileSystemError() throws {
        let box = try Sandbox()
        XCTAssertThrowsError(try TypstBuffer(contentsOf: box.url.appendingPathComponent("nope.typ")))
    }

    func testALargeFileRoundTrips() throws {
        let line = "#let f(x) = x * 2 // è 😀 çà\r\n"
        let original = utf8(String(repeating: line, count: 150_000))   // ~5 MB
        let result = try roundTrip(original)
        XCTAssertEqual(result.written, original)
    }
}

// MARK: - Buffer state

@MainActor
final class TypstBufferStateTests: XCTestCase {
    func testAnUntitledBufferHasNowhereToSaveUntilItIsGivenAPlace() throws {
        let box = try Sandbox()
        let buffer = TypstBuffer()
        XCTAssertTrue(buffer.needsSaveAs)
        XCTAssertFalse(buffer.isDirty)
        XCTAssertNil(buffer.url)
        XCTAssertNil(buffer.makeSavePlan())
        XCTAssertThrowsError(try buffer.save()) { XCTAssertEqual($0 as? TypstBuffer.SaveError, .noDestination) }

        buffer.replaceText("= Nuovo\n")
        XCTAssertTrue(buffer.isDirty)
        let target = box.url.appendingPathComponent("new.typ")
        try buffer.save(to: target)
        XCTAssertEqual(buffer.url, target)
        XCTAssertFalse(buffer.needsSaveAs)
        XCTAssertFalse(buffer.isDirty)
        XCTAssertEqual(try Data(contentsOf: target), utf8("= Nuovo\n"))
        XCTAssertNotNil(buffer.referenceModificationDate)
    }

    func testDirtyFollowsTheTextNotTheNumberOfEdits() throws {
        let box = try Sandbox()
        let buffer = try TypstBuffer(contentsOf: try box.file("a.typ", utf8("abc\n")))
        buffer.replaceText("abd\n")                 // same length, different text
        XCTAssertTrue(buffer.isDirty)
        buffer.replaceText("abc\n")                 // back to what the file holds
        XCTAssertFalse(buffer.isDirty)
        buffer.replaceText("abc\nmore\n")           // different length
        XCTAssertTrue(buffer.isDirty)
        buffer.replaceText("abc\n")
        XCTAssertFalse(buffer.isDirty)
    }

    func testStrayCarriageReturnsFromTheEditorAreFolded() {
        let buffer = TypstBuffer()
        buffer.replaceText("a\r\nb\rc\n")
        XCTAssertEqual(buffer.text, "a\nb\nc\n")
        XCTAssertEqual(TypstBuffer(text: "x\r\ny").text, "x\ny")
    }

    func testTheTextCanChangeWhileASaveIsInFlight() throws {
        let box = try Sandbox()
        let target = try box.file("a.typ", utf8("one\n"))
        let buffer = try TypstBuffer(contentsOf: target)
        buffer.replaceText("two\n")
        let plan = try XCTUnwrap(buffer.makeSavePlan())
        let result = try TypstFileWriter.save(plan)       // the write runs "elsewhere"
        buffer.replaceText("three\n")                     // the user keeps typing
        XCTAssertTrue(buffer.didSave(result))
        XCTAssertEqual(buffer.savedText, "two\n")
        XCTAssertEqual(buffer.text, "three\n")
        XCTAssertTrue(buffer.isDirty, "the text moved on after what was written")
        XCTAssertEqual(try Data(contentsOf: target), utf8("two\n"))
    }

    func testAnOlderResultNeverOverwritesANewerOne() throws {
        let box = try Sandbox()
        let target = try box.file("a.typ", utf8("zero\n"))
        let buffer = try TypstBuffer(contentsOf: target)
        buffer.replaceText("first\n")
        let first = try TypstFileWriter.save(try XCTUnwrap(buffer.makeSavePlan()))
        buffer.replaceText("second\n")
        let second = try TypstFileWriter.save(try XCTUnwrap(buffer.makeSavePlan()))
        XCTAssertTrue(buffer.didSave(second))
        XCTAssertFalse(buffer.didSave(first), "a result that arrives late is ignored")
        XCTAssertEqual(buffer.savedText, "second\n")
        XCTAssertFalse(buffer.isDirty)
    }

    func testSavingToAnotherFileMovesTheBufferThere() throws {
        let box = try Sandbox()
        let original = try box.file("a.typ", utf8("= A\n"))
        let buffer = try TypstBuffer(contentsOf: original)
        buffer.replaceText("= B\n")
        let copy = box.url.appendingPathComponent("b.typ")
        try buffer.save(to: copy)
        XCTAssertEqual(buffer.url, copy)
        XCTAssertEqual(try Data(contentsOf: original), utf8("= A\n"), "Save As leaves the first file alone")
        XCTAssertEqual(try Data(contentsOf: copy), utf8("= B\n"))
    }

    func testTheReferenceDateIsTheFilesDate() throws {
        let box = try Sandbox()
        let target = try box.file("a.typ", utf8("x\n"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: target.path)
        let buffer = try TypstBuffer(contentsOf: target)
        XCTAssertEqual(buffer.referenceModificationDate, Date(timeIntervalSince1970: 1_700_000_000))
        buffer.replaceText("y\n")
        let result = try buffer.save()
        let onDisk = try FileManager.default.attributesOfItem(atPath: target.path)[.modificationDate] as? Date
        XCTAssertEqual(buffer.referenceModificationDate, onDisk)
        XCTAssertEqual(result.modificationDate, onDisk)
        XCTAssertNotEqual(buffer.referenceModificationDate, Date(timeIntervalSince1970: 1_700_000_000))
    }
}

// MARK: - The writer

final class TypstFileWriterTests: XCTestCase {
    func testTheFileIsReplacedAndNothingIsLeftBesideIt() throws {
        let box = try Sandbox()
        let target = try box.file("paper.typ", utf8("old"))
        let written = try TypstFileWriter.write(utf8("new"), to: target, reusingScratchDir: nil)
        XCTAssertEqual(try Data(contentsOf: target), utf8("new"))
        XCTAssertEqual(box.contents, ["paper.typ"], "no temporary file in the user's folder")
        XCTAssertEqual((try FileManager.default.contentsOfDirectory(atPath: written.scratchDir.path)).count, 0,
                       "the temporary file is consumed by the replace")
    }

    func testPermissionsAndExtendedAttributesSurviveTheReplace() throws {
        let box = try Sandbox()
        let target = try box.file("paper.typ", utf8("old"))
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        let value = Array("hello".utf8)
        XCTAssertEqual(setxattr(target.path, "io.github.glossa.test", value, value.count, 0, 0), 0)
        _ = try TypstFileWriter.write(utf8("new"), to: target, reusingScratchDir: nil)
        let permissions = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o640)
        var buffer = [UInt8](repeating: 0, count: 16)
        let length = getxattr(target.path, "io.github.glossa.test", &buffer, buffer.count, 0, 0)
        XCTAssertEqual(length, 5)
        XCTAssertEqual(String(decoding: buffer.prefix(max(0, length)), as: UTF8.self), "hello")
    }

    func testAFailedReplaceLeavesTheOriginalUntouchedAndNoTemporaryFile() throws {
        let box = try Sandbox()
        let target = try box.file("paper.typ", utf8("precious"))
        // The replace needs to write into the folder; without that it cannot complete.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: box.url.path)
        let scratchBefore = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        XCTAssertThrowsError(try TypstFileWriter.write(utf8("replacement"), to: target, reusingScratchDir: scratchBefore))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.url.path)
        XCTAssertEqual(try Data(contentsOf: target), utf8("precious"))
        XCTAssertEqual(box.contents, ["paper.typ"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratchBefore.path).count, 0, "the temporary file is removed on failure")
    }

    func testANewPathIsCreatedAndAMissingFolderIsAnError() throws {
        let box = try Sandbox()
        let fresh = box.url.appendingPathComponent("fresh.typ")
        _ = try TypstFileWriter.write(utf8("hi"), to: fresh, reusingScratchDir: nil)
        XCTAssertEqual(try Data(contentsOf: fresh), utf8("hi"))
        let orphan = box.url.appendingPathComponent("missing-folder/x.typ")
        XCTAssertThrowsError(try TypstFileWriter.write(utf8("hi"), to: orphan, reusingScratchDir: nil))
        XCTAssertEqual(box.contents, ["fresh.typ"])
    }

    func testTheScratchFolderIsReusedWhileItExistsAndReplacedWhenItDoesNot() throws {
        let box = try Sandbox()
        let target = try box.file("a.typ", utf8("0"))
        let first = try TypstFileWriter.write(utf8("1"), to: target, reusingScratchDir: nil)
        let second = try TypstFileWriter.write(utf8("2"), to: target, reusingScratchDir: first.scratchDir)
        XCTAssertEqual(second.scratchDir, first.scratchDir)
        try FileManager.default.removeItem(at: first.scratchDir)
        let third = try TypstFileWriter.write(utf8("3"), to: target, reusingScratchDir: first.scratchDir)
        XCTAssertEqual(try Data(contentsOf: target), utf8("3"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: third.scratchDir.path))
    }

    func testSavesAtTheSameTimeNeverTearTheFile() throws {
        let box = try Sandbox()
        let target = try box.file("a.typ", utf8("start"))
        let first = try TypstFileWriter.write(utf8("warm"), to: target, reusingScratchDir: nil)
        let contents = (0..<24).map { index in utf8("version \(index): " + String(repeating: "x", count: 50_000 + index)) }
        let failures = NSLock()
        var errors: [Error] = []
        DispatchQueue.concurrentPerform(iterations: contents.count) { index in
            do { _ = try TypstFileWriter.write(contents[index], to: target, reusingScratchDir: first.scratchDir) }
            catch { failures.lock(); errors.append(error); failures.unlock() }
        }
        XCTAssertTrue(errors.isEmpty, "\(errors)")
        XCTAssertTrue(contents.contains(try Data(contentsOf: target)), "the file is exactly one of the versions, not a mix")
        XCTAssertEqual(box.contents, ["a.typ"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: first.scratchDir.path).count, 0)
    }

    func testTheSavePlanEncodesWithTheFidelityItCarries() throws {
        let box = try Sandbox()
        let target = box.url.appendingPathComponent("a.typ")
        var fidelity = TextFileFidelity.utf8LF
        fidelity.lineEnding = .crlf
        fidelity.hadUTF8BOM = true
        let result = try TypstFileWriter.save(TypstSavePlan(sequence: 1, text: "a\nb\n", fidelity: fidelity, url: target, reusingScratchDirectory: nil))
        XCTAssertEqual(try Data(contentsOf: target), bytes([0xEF, 0xBB, 0xBF]) + utf8("a\r\nb\r\n"))
        XCTAssertEqual(result.writtenText, "a\nb\n")
        XCTAssertFalse(result.downgradedToUTF8)
    }
}
