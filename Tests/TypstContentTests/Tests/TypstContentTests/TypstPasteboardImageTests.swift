import AppKit
import XCTest
@testable import TypstContent

/// T6.1b: what on the pasteboard counts as a picture to paste.
@MainActor
final class TypstPasteboardImageTests: XCTestCase {
    private var board: NSPasteboard!
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        board = NSPasteboard(name: NSPasteboard.Name("glossa.test.\(UUID().uuidString)"))
        board.clearContents()
        folder = fm.temporaryDirectory.appendingPathComponent("glossa-pb-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        board.releaseGlobally()
        try? fm.removeItem(at: folder)
    }

    private func pngData() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    func testAnEmptyPasteboardIsNothing() {
        XCTAssertNil(TypstPasteboardImage.content(in: board))
    }

    func testPlainTextIsNothingToDoWithPictures() {
        board.setString("hello", forType: .string)
        XCTAssertNil(TypstPasteboardImage.content(in: board))
    }

    func testPNGBytesAreAPicture() throws {
        let png = try pngData()
        board.setData(png, forType: .png)
        XCTAssertEqual(TypstPasteboardImage.content(in: board), .data(png))
    }

    func testTIFFBytesBecomePNG() throws {
        let png = try pngData()
        let tiff = try XCTUnwrap(NSBitmapImageRep(data: png)?.tiffRepresentation)
        board.setData(tiff, forType: .tiff)
        guard case .data(let data)? = TypstPasteboardImage.content(in: board) else { return XCTFail("no picture") }
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "PNG signature")
    }

    func testTextThatCameWithAPictureWins() throws {
        board.setData(try pngData(), forType: .png)
        board.setString("A1\tB1", forType: .string)
        XCTAssertNil(TypstPasteboardImage.content(in: board), "a spreadsheet range is pasted as text")
    }

    func testPictureFilesCopiedInFinderAreFiles() throws {
        let a = try file("a.png"), b = try file("b.JPG")
        board.writeObjects([a as NSURL, b as NSURL])
        guard case .files(let urls)? = TypstPasteboardImage.content(in: board) else { return XCTFail("no files") }
        XCTAssertEqual(urls.map(\.lastPathComponent).sorted(), ["a.png", "b.JPG"])
    }

    func testFilesWinOverTheTextOfTheirNames() throws {
        let a = try file("a.png")
        board.writeObjects([a as NSURL])
        board.setString("a.png", forType: .string)
        guard case .files? = TypstPasteboardImage.content(in: board) else { return XCTFail("no files") }
    }

    func testFilesThatAreNotAllPicturesAreNotPasted() throws {
        board.writeObjects([try file("a.png") as NSURL, try file("notes.txt") as NSURL])
        XCTAssertNil(TypstPasteboardImage.content(in: board))
    }

    func testAFileThatIsNotAPictureIsNotPasted() throws {
        board.writeObjects([try file("main.typ") as NSURL])
        XCTAssertNil(TypstPasteboardImage.content(in: board))
    }
}
