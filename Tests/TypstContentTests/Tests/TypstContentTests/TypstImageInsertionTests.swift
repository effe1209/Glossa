import Foundation
import XCTest
@testable import TypstContent

/// T4b.5: copying a picture next to the document, and the ways inserting one can go.
final class TypstAssetImporterTests: XCTestCase {
    private var root: URL!
    private var doc: URL { root.appendingPathComponent("doc", isDirectory: true) }
    private var pictures: URL { root.appendingPathComponent("pictures", isDirectory: true) }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("glossa-assets-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: doc, withIntermediateDirectories: true)
        try fm.createDirectory(at: pictures, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: doc.path)
        try? fm.removeItem(at: root)
    }

    @discardableResult
    private func picture(_ name: String, _ content: String = "pixels", in folder: URL? = nil) throws -> URL {
        let url = (folder ?? pictures).appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    private func assetFiles() -> [String] { ((try? fm.contentsOfDirectory(atPath: doc.appendingPathComponent("assets").path)) ?? []).sorted() }

    // MARK: Names and paths

    func testUniqueNamesCountUpBeforeTheExtension() {
        let taken: Set<String> = ["a.png", "a 2.png", "a 3.png"]
        XCTAssertEqual(TypstAssetImporter.uniqueName(for: "a.png") { taken.contains($0) }, "a 4.png")
        XCTAssertEqual(TypstAssetImporter.uniqueName(for: "b.png") { taken.contains($0) }, "b.png")
        XCTAssertEqual(TypstAssetImporter.uniqueName(for: "noext") { $0 == "noext" }, "noext 2")
        XCTAssertEqual(TypstAssetImporter.uniqueName(for: "photo.final.jpg") { $0 == "photo.final.jpg" }, "photo.final 2.jpg")
    }

    func testRelativePathsGoUpAndDown() {
        let base = URL(fileURLWithPath: "/tmp/proj/chapters")
        XCTAssertEqual(TypstAssetImporter.relativePath(of: URL(fileURLWithPath: "/tmp/proj/chapters/assets/a.png"), from: base), "assets/a.png")
        XCTAssertEqual(TypstAssetImporter.relativePath(of: URL(fileURLWithPath: "/tmp/proj/assets/a.png"), from: base), "../assets/a.png")
        XCTAssertEqual(TypstAssetImporter.relativePath(of: URL(fileURLWithPath: "/tmp/other/a.png"), from: base), "../../other/a.png")
    }

    func testALinkedFolderIsTheSamePlace() throws {
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: doc)
        XCTAssertEqual(TypstAssetImporter.relativePath(of: doc.appendingPathComponent("assets/a.png"), from: link), "assets/a.png")
        XCTAssertTrue(TypstAssetImporter.isInside(doc.appendingPathComponent("assets/a.png"), folder: link))
        XCTAssertFalse(TypstAssetImporter.isInside(doc, folder: doc), "a folder is not inside itself")
        XCTAssertFalse(TypstAssetImporter.isInside(root.appendingPathComponent("docs/x"), folder: doc), "a sibling with the same start is not inside")
    }

    func testTmpAndPrivateTmpAreTheSamePlaceOnMacOS() {
        XCTAssertEqual(TypstAssetImporter.relativePath(of: URL(fileURLWithPath: "/tmp/x/assets/a.png"), from: URL(fileURLWithPath: "/private/tmp/x")), "assets/a.png")
        XCTAssertEqual(TypstAssetImporter.relativePath(of: URL(fileURLWithPath: "/private/tmp/x/assets/a.png"), from: URL(fileURLWithPath: "/tmp/x")), "assets/a.png")
        XCTAssertTrue(TypstAssetImporter.isInside(URL(fileURLWithPath: "/tmp/x/assets/a.png"), folder: URL(fileURLWithPath: "/private/tmp/x/assets")))
    }

    func testOnlyPicturesTypstCanShow() {
        for name in ["a.png", "a.JPG", "a.jpeg", "a.gif", "a.svg", "a.webp", "a.pdf"] {
            XCTAssertTrue(TypstAssetImporter.isImage(URL(fileURLWithPath: "/x/\(name)")), name)
        }
        for name in ["a.txt", "a", "a.png.zip", "a.heic"] {
            XCTAssertFalse(TypstAssetImporter.isImage(URL(fileURLWithPath: "/x/\(name)")), name)
        }
    }

    // MARK: Copying

    func testItCopiesIntoAnAssetsFolderMadeForIt() throws {
        let source = try picture("cat.png", "meow")
        let result = try TypstAssetImporter.importImage(source, documentDirectory: doc)
        XCTAssertEqual(result, TypstAssetImporter.Result(relativePath: "assets/cat.png", copied: true))
        XCTAssertEqual(try String(contentsOf: doc.appendingPathComponent("assets/cat.png")), "meow")
        XCTAssertTrue(fm.fileExists(atPath: source.path), "the original stays where it was")
    }

    func testADifferentPictureWithTheSameNameGetsANumber() throws {
        _ = try TypstAssetImporter.importImage(try picture("cat.png", "one"), documentDirectory: doc)
        let second = try TypstAssetImporter.importImage(try picture("cat.png", "two", in: root.appendingPathComponent("elsewhere")), documentDirectory: doc)
        XCTAssertEqual(second.relativePath, "assets/cat 2.png")
        XCTAssertTrue(second.copied)
        let third = try TypstAssetImporter.importImage(try picture("cat.png", "three", in: root.appendingPathComponent("more")), documentDirectory: doc)
        XCTAssertEqual(third.relativePath, "assets/cat 3.png")
        XCTAssertEqual(assetFiles(), ["cat 2.png", "cat 3.png", "cat.png"])
    }

    func testTheSamePictureTwiceIsOneFile() throws {
        let source = try picture("cat.png", "meow")
        _ = try TypstAssetImporter.importImage(source, documentDirectory: doc)
        let again = try TypstAssetImporter.importImage(source, documentDirectory: doc)
        XCTAssertEqual(again, TypstAssetImporter.Result(relativePath: "assets/cat.png", copied: false))
        XCTAssertEqual(assetFiles(), ["cat.png"])
    }

    func testTheSamePictureAfterANumberedCopyIsFoundToo() throws {
        _ = try TypstAssetImporter.importImage(try picture("cat.png", "one"), documentDirectory: doc)
        let two = try picture("cat.png", "two", in: root.appendingPathComponent("elsewhere"))
        let first = try TypstAssetImporter.importImage(two, documentDirectory: doc)
        XCTAssertEqual(first.relativePath, "assets/cat 2.png")
        let again = try TypstAssetImporter.importImage(two, documentDirectory: doc)
        XCTAssertEqual(again, TypstAssetImporter.Result(relativePath: "assets/cat 2.png", copied: false))
        XCTAssertEqual(assetFiles(), ["cat 2.png", "cat.png"])
    }

    func testAPictureAlreadyInAssetsIsUsedWhereItIs() throws {
        let inside = try picture("deep/dog.png", in: doc.appendingPathComponent("assets"))
        let result = try TypstAssetImporter.importImage(inside, documentDirectory: doc)
        XCTAssertEqual(result, TypstAssetImporter.Result(relativePath: "assets/deep/dog.png", copied: false))
        XCTAssertEqual(assetFiles(), ["deep"], "nothing was copied")
    }

    func testAFileNextToTheDocumentButNotInAssetsIsCopiedAll_theSame() throws {
        let beside = try picture("map.svg", in: doc)
        let result = try TypstAssetImporter.importImage(beside, documentDirectory: doc)
        XCTAssertEqual(result.relativePath, "assets/map.svg")
        XCTAssertTrue(result.copied)
    }

    func testTheExtensionCaseIsKeptAndAnyCaseIsAccepted() throws {
        let result = try TypstAssetImporter.importImage(try picture("Scan.PNG"), documentDirectory: doc)
        XCTAssertEqual(result.relativePath, "assets/Scan.PNG")
    }

    func testNamesWithSpacesAndAccentsSurvive() throws {
        let result = try TypstAssetImporter.importImage(try picture("città 😀 1.png"), documentDirectory: doc)
        XCTAssertEqual(result.relativePath, "assets/città 😀 1.png")
        XCTAssertEqual(assetFiles(), ["città 😀 1.png"])
    }

    func testSomethingThatIsNotAPictureIsRefused() throws {
        let text = try picture("notes.txt")
        XCTAssertThrowsError(try TypstAssetImporter.importImage(text, documentDirectory: doc)) {
            XCTAssertEqual($0 as? TypstAssetImporter.ImportError, .notAnImage("notes.txt"))
        }
        XCTAssertFalse(fm.fileExists(atPath: doc.appendingPathComponent("assets").path), "and no folder is made for it")
    }

    func testAFolderThatCannotBeWrittenToIsReportedAsSuch() throws {
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: doc.path)
        XCTAssertThrowsError(try TypstAssetImporter.importImage(try picture("cat.png"), documentDirectory: doc)) {
            guard case .notWritable = $0 as? TypstAssetImporter.ImportError else { return XCTFail("\($0)") }
        }
    }

    func testAFileCalledAssetsInTheWayIsReported() throws {
        try Data("x".utf8).write(to: doc.appendingPathComponent("assets"))
        XCTAssertThrowsError(try TypstAssetImporter.importImage(try picture("cat.png"), documentDirectory: doc)) {
            guard case .notWritable = $0 as? TypstAssetImporter.ImportError else { return XCTFail("\($0)") }
        }
    }

    func testAMissingSourceIsACopyFailureNotACrash() {
        let ghost = pictures.appendingPathComponent("ghost.png")
        XCTAssertThrowsError(try TypstAssetImporter.importImage(ghost, documentDirectory: doc)) {
            guard case .copyFailed = $0 as? TypstAssetImporter.ImportError else { return XCTFail("\($0)") }
        }
    }
}

/// The flow around it, with the panels replaced.
@MainActor
final class TypstImageInsertionFlowTests: XCTestCase {
    private let document = URL(fileURLWithPath: "/work/book/main.typ")
    private let folder = URL(fileURLWithPath: "/work/book", isDirectory: true)
    private let picked = URL(fileURLWithPath: "/pics/cat.png")

    private final class Log {
        var picks = 0
        var accessRequests: [URL] = []
        var told: [(String, String)] = []
        var imports: [(URL, URL)] = []
    }

    private func seams(_ log: Log, pick: URL?? = nil, grant: URL? = nil,
                       importer: @escaping (URL, URL) throws -> TypstAssetImporter.Result) -> TypstImageInsertion.Seams {
        TypstImageInsertion.Seams(
            pickImage: { log.picks += 1; return pick ?? self.picked },
            requestFolderAccess: { log.accessRequests.append($0); return grant },
            tell: { log.told.append(($0, $1)) },
            importer: { log.imports.append(($0, $1)); return try importer($0, $1) })
    }

    private let ok = TypstAssetImporter.Result(relativePath: "assets/cat.png", copied: true)

    func testAnUnsavedDocumentIsToldToSaveFirstAndNothingIsAsked() {
        let log = Log()
        let outcome = TypstImageInsertion.run(.image, documentURL: nil, seams: seams(log) { _, _ in self.ok })
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(log.picks, 0)
        XCTAssertEqual(log.told.first?.0, "Save the document first")
    }

    func testCancellingThePanelSaysNothing() {
        let log = Log()
        let outcome = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log, pick: .some(nil)) { _, _ in self.ok })
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(log.told.isEmpty)
        XCTAssertTrue(log.imports.isEmpty)
    }

    func testAPictureIsCopiedNextToTheDocumentAndInsertedByItsRelativePath() {
        let log = Log()
        let outcome = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log) { _, _ in self.ok })
        XCTAssertEqual(outcome, .insert(TypstSnippets.image(path: "assets/cat.png")))
        XCTAssertEqual(log.imports.first?.0, picked)
        XCTAssertEqual(log.imports.first?.1, folder, "the document's own folder")
        XCTAssertTrue(log.accessRequests.isEmpty, "no permission asked when the copy works")
    }

    func testAFigureWrapsTheCopy() {
        let log = Log()
        let outcome = TypstImageInsertion.run(.figure, documentURL: document, seams: seams(log) { _, _ in self.ok })
        XCTAssertEqual(outcome, .insert(TypstSnippets.figure(path: "assets/cat.png")))
    }

    func testWhenTheSandboxRefusesTheFolderIsAskedForAndTheCopyTriedAgain() {
        let log = Log()
        var calls = 0
        let outcome = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log, grant: folder) { _, _ in
            calls += 1
            if calls == 1 { throw TypstAssetImporter.ImportError.notWritable("denied") }
            return self.ok
        })
        XCTAssertEqual(outcome, .insert(TypstSnippets.image(path: "assets/cat.png")))
        XCTAssertEqual(log.accessRequests, [folder])
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(log.told.isEmpty)
    }

    func testAFolderAboveTheDocumentIsEnough() {
        let log = Log()
        var calls = 0
        let outcome = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log, grant: URL(fileURLWithPath: "/work")) { _, _ in
            calls += 1
            if calls == 1 { throw TypstAssetImporter.ImportError.notWritable("denied") }
            return self.ok
        })
        XCTAssertEqual(outcome, .insert(TypstSnippets.image(path: "assets/cat.png")))
    }

    func testRefusingTheFolderLeavesTheDocumentAloneAndSaysWhy() {
        let log = Log()
        let outcome = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log, grant: nil) { _, _ in
            throw TypstAssetImporter.ImportError.notWritable("denied")
        })
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(log.told.first?.0, "Couldn’t copy the image")
        XCTAssertEqual(log.imports.count, 1, "no second try without permission")
    }

    func testAnotherFolderThanTheDocumentsDoesNotCount() {
        let log = Log()
        let outcome = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log, grant: URL(fileURLWithPath: "/work/other")) { _, _ in
            throw TypstAssetImporter.ImportError.notWritable("denied")
        })
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(log.told.first?.0, "That is not the document’s folder")
        XCTAssertEqual(log.imports.count, 1)
    }

    func testAFolderBelowTheDocumentDoesNotCountEither() {
        XCTAssertFalse(TypstImageInsertion.covers(URL(fileURLWithPath: "/work/book/chapters"), folder))
        XCTAssertTrue(TypstImageInsertion.covers(folder, folder))
        XCTAssertTrue(TypstImageInsertion.covers(URL(fileURLWithPath: "/"), folder))
        XCTAssertFalse(TypstImageInsertion.covers(URL(fileURLWithPath: "/work/boo"), folder), "a name that only starts the same")
    }

    func testAPermissionThatStillDoesNotWorkIsReported() {
        let log = Log()
        let outcome = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log, grant: folder) { _, _ in
            throw TypstAssetImporter.ImportError.notWritable("still denied")
        })
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(log.accessRequests.count, 1, "asked once, not again")
        XCTAssertEqual(log.told.first?.0, "Couldn’t insert the image")
    }

    func testOtherErrorsAreReportedWithoutAskingForAnything() {
        let log = Log()
        let outcome = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log) { _, _ in
            throw TypstAssetImporter.ImportError.notAnImage("cat.txt")
        })
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(log.accessRequests.isEmpty)
        XCTAssertTrue(log.told.first?.1.contains("cat.txt") == true)
        let log2 = Log()
        let other = TypstImageInsertion.run(.image, documentURL: document, seams: seams(log2) { _, _ in
            throw CocoaError(.fileReadNoSuchFile)
        })
        XCTAssertEqual(other, .failed)
        XCTAssertEqual(log2.told.count, 1)
    }
}

/// T6.1b: a picture pasted in the source.
final class TypstPastedImageImportTests: XCTestCase {
    private var doc: URL!
    private let fm = FileManager.default
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

    override func setUpWithError() throws {
        doc = fm.temporaryDirectory.appendingPathComponent("glossa-paste-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: doc, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: doc.path)
        try? fm.removeItem(at: doc)
    }

    private func assets() -> [String] { ((try? fm.contentsOfDirectory(atPath: doc.appendingPathComponent("assets").path)) ?? []).sorted() }

    func testThePastedNameHasTheTimeToTheSecond() {
        let date = Date(timeIntervalSince1970: 0)
        let name = TypstAssetImporter.pastedImageName(at: date)
        XCTAssertTrue(name.hasPrefix("Pasted image 19"), name)
        XCTAssertTrue(name.hasSuffix(".png"), name)
        XCTAssertEqual(name.count, "Pasted image 19700101000000.png".count)
    }

    func testThePictureIsWrittenInAssetsAndItsPathSaid() throws {
        let result = try TypstAssetImporter.importImageData(png, name: "Pasted image 1.png", documentDirectory: doc)
        XCTAssertEqual(result, TypstAssetImporter.Result(relativePath: "assets/Pasted image 1.png", copied: true))
        XCTAssertEqual(try Data(contentsOf: doc.appendingPathComponent("assets/Pasted image 1.png")), png)
    }

    func testTheSamePictureTwiceIsOneFile() throws {
        _ = try TypstAssetImporter.importImageData(png, name: "p.png", documentDirectory: doc)
        let again = try TypstAssetImporter.importImageData(png, name: "p.png", documentDirectory: doc)
        XCTAssertEqual(again, TypstAssetImporter.Result(relativePath: "assets/p.png", copied: false))
        XCTAssertEqual(assets(), ["p.png"])
    }

    func testADifferentPictureWithTheSameNameGetsANumber() throws {
        _ = try TypstAssetImporter.importImageData(png, name: "p.png", documentDirectory: doc)
        let other = Data([9, 9, 9])
        let second = try TypstAssetImporter.importImageData(other, name: "p.png", documentDirectory: doc)
        XCTAssertEqual(second.relativePath, "assets/p 2.png")
        XCTAssertTrue(second.copied)
        XCTAssertEqual(assets(), ["p 2.png", "p.png"])
        XCTAssertEqual(try Data(contentsOf: doc.appendingPathComponent("assets/p.png")), png, "the first is not overwritten")
        let third = try TypstAssetImporter.importImageData(other, name: "p.png", documentDirectory: doc)
        XCTAssertEqual(third, TypstAssetImporter.Result(relativePath: "assets/p 2.png", copied: false), "the second again is the second")
    }

    func testAFileInTheWayOfAssetsIsNotWritable() throws {
        try Data("x".utf8).write(to: doc.appendingPathComponent("assets"))
        XCTAssertThrowsError(try TypstAssetImporter.importImageData(png, name: "p.png", documentDirectory: doc)) {
            guard case TypstAssetImporter.ImportError.notWritable = $0 else { return XCTFail("\($0)") }
        }
    }

    func testAFolderThatCannotBeWrittenIsNotWritable() throws {
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: doc.path)
        XCTAssertThrowsError(try TypstAssetImporter.importImageData(png, name: "p.png", documentDirectory: doc)) {
            guard case TypstAssetImporter.ImportError.notWritable = $0 else { return XCTFail("\($0)") }
        }
    }
}

@MainActor
final class TypstPasteFlowTests: XCTestCase {
    private let document = URL(fileURLWithPath: "/work/book/main.typ")
    private let folder = URL(fileURLWithPath: "/work/book", isDirectory: true)
    private let bytes = Data([1, 2, 3])

    private final class Log {
        var told: [(String, String)] = []
        var asked: [URL] = []
        var files: [(URL, URL)] = []
        var data: [(Data, String, URL)] = []
    }

    private func seams(_ log: Log, grant: URL? = nil,
                       data: @escaping (Data, String, URL) throws -> TypstAssetImporter.Result = { _, name, _ in .init(relativePath: "assets/\(name)", copied: true) },
                       file: @escaping (URL, URL) throws -> TypstAssetImporter.Result = { url, _ in .init(relativePath: "assets/\(url.lastPathComponent)", copied: true) })
        -> TypstImageInsertion.Seams {
        TypstImageInsertion.Seams(
            requestFolderAccess: { log.asked.append($0); return grant },
            tell: { log.told.append(($0, $1)) },
            importer: { log.files.append(($0, $1)); return try file($0, $1) },
            dataImporter: { log.data.append(($0, $1, $2)); return try data($0, $1, $2) },
            pastedName: { "Pasted.png" })
    }

    func testAPastedPictureIsBroughtInAndInsertedAsAnImage() {
        let log = Log()
        let outcome = TypstImageInsertion.paste([.data(bytes)], documentURL: document, seams: seams(log))
        XCTAssertEqual(outcome, .insert(TypstSnippets.image(path: "assets/Pasted.png")))
        XCTAssertEqual(log.data.first?.0, bytes)
        XCTAssertEqual(log.data.first?.1, "Pasted.png")
        XCTAssertEqual(log.data.first?.2, folder)
        XCTAssertTrue(log.told.isEmpty)
    }

    func testAPastedFileIsCopiedLikeAPickedOne() {
        let log = Log()
        let url = URL(fileURLWithPath: "/pics/cat.png")
        let outcome = TypstImageInsertion.paste([.file(url)], documentURL: document, seams: seams(log))
        XCTAssertEqual(outcome, .insert(TypstSnippets.image(path: "assets/cat.png")))
        XCTAssertEqual(log.files.first?.0, url)
        XCTAssertEqual(log.files.first?.1, folder)
    }

    func testSeveralFilesAreOneInsertionWithAnImageEach() {
        let log = Log()
        let urls = ["a.png", "b.jpg"].map { URL(fileURLWithPath: "/pics/\($0)") }
        let outcome = TypstImageInsertion.paste(urls.map(TypstImageInsertion.Item.file), documentURL: document, seams: seams(log))
        XCTAssertEqual(outcome, .insert(TypstSnippets.images(paths: ["assets/a.png", "assets/b.jpg"])))
        guard case .insert(let snippet) = outcome else { return XCTFail() }
        let text = snippet.expanded.text
        XCTAssertEqual(text, "#align(center)[\n  #image(\"assets/a.png\", width: 50%)\n]\n\n#align(center)[\n  #image(\"assets/b.jpg\", width: 50%)\n]")
        XCTAssertEqual(snippet.expanded.placeholders.count, 2)
    }

    func testAnUnsavedDocumentIsToldToSaveFirst() {
        let log = Log()
        XCTAssertEqual(TypstImageInsertion.paste([.data(bytes)], documentURL: nil, seams: seams(log)), .failed)
        XCTAssertEqual(log.told.first?.0, "Save the document first")
        XCTAssertTrue(log.data.isEmpty)
    }

    func testWhenTheSandboxRefusesTheFolderIsAskedOnceForTheWholePaste() {
        let log = Log()
        var allowed = false
        let base = seams(log, grant: folder, file: { url, _ in
            if !allowed { throw TypstAssetImporter.ImportError.notWritable("denied") }
            return .init(relativePath: "assets/\(url.lastPathComponent)", copied: true)
        })
        var granting = base
        granting.requestFolderAccess = { log.asked.append($0); allowed = true; return self.folder }
        let outcome = TypstImageInsertion.paste(
            [.file(URL(fileURLWithPath: "/p/a.png")), .file(URL(fileURLWithPath: "/p/b.png"))], documentURL: document, seams: granting)
        XCTAssertEqual(outcome, .insert(TypstSnippets.images(paths: ["assets/a.png", "assets/b.png"])))
        XCTAssertEqual(log.asked, [folder], "once, though two pictures were pasted")
    }

    func testARefusalAfterTheGrantIsNotAskedAgain() {
        let log = Log()
        var granted = false
        var granting = seams(log, grant: folder, file: { url, _ in
            if !granted || url.lastPathComponent == "b.png" { throw TypstAssetImporter.ImportError.notWritable("denied") }
            return .init(relativePath: "assets/\(url.lastPathComponent)", copied: true)
        })
        granting.requestFolderAccess = { log.asked.append($0); granted = true; return self.folder }
        let outcome = TypstImageInsertion.paste(
            [.file(URL(fileURLWithPath: "/p/a.png")), .file(URL(fileURLWithPath: "/p/b.png"))], documentURL: document, seams: granting)
        XCTAssertEqual(outcome, .failed, "the second picture still cannot be written")
        XCTAssertEqual(log.asked.count, 1, "the reader is not asked a second time in one paste")
    }

    func testARefusedFolderFailsAndTellsWhy() {
        let log = Log()
        let outcome = TypstImageInsertion.paste([.data(bytes)], documentURL: document,
                                                seams: seams(log, grant: nil, data: { _, _, _ in throw TypstAssetImporter.ImportError.notWritable("denied") }))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(log.told.first?.0, "Couldn’t copy the image")
    }

    func testAFolderThatIsNotTheDocumentsIsRefused() {
        let log = Log()
        let outcome = TypstImageInsertion.paste([.data(bytes)], documentURL: document,
                                                seams: seams(log, grant: URL(fileURLWithPath: "/elsewhere"),
                                                             data: { _, _, _ in throw TypstAssetImporter.ImportError.notWritable("denied") }))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(log.told.first?.0, "That is not the document’s folder")
    }

    func testAFailureOfTheCopyIsToldAndNothingIsInserted() {
        let log = Log()
        let outcome = TypstImageInsertion.paste([.data(bytes)], documentURL: document,
                                                seams: seams(log, data: { _, _, _ in throw TypstAssetImporter.ImportError.copyFailed("disk full") }))
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(log.told.first?.1.contains("disk full") == true)
        XCTAssertTrue(log.asked.isEmpty)
    }

    func testNothingToPasteDoesNothing() {
        let log = Log()
        XCTAssertEqual(TypstImageInsertion.paste([], documentURL: document, seams: seams(log)), .cancelled)
        XCTAssertTrue(log.told.isEmpty)
    }
}
