import Foundation
import XCTest
import TypstCore
@testable import TypstContent

/// A project's own `fonts` folder: where it is, when it has changed, and the engine made from it.
final class TypstProjectFontsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private let arial = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
    private let courier = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Courier New.ttf")
    private let georgia = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Georgia.ttf")
    private let verdana = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Verdana.ttf")

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("glossa-fonts-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: root) }

    private var fonts: URL { root.appendingPathComponent("fonts", isDirectory: true) }

    private func put(_ source: URL, as name: String? = nil, in folder: URL? = nil) throws {
        let target = folder ?? fonts
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: target.appendingPathComponent(name ?? source.lastPathComponent))
    }

    // MARK: The folder

    func testThereIsNoFontsFolderUntilTheProjectHasOne() throws {
        XCTAssertNil(TypstProjectFonts.folder(in: root))
        try fm.createDirectory(at: fonts, withIntermediateDirectories: true)
        XCTAssertEqual(TypstProjectFonts.folder(in: root)?.lastPathComponent, "fonts")
    }

    func testAFileOrALinkNamedFontsIsNotTheFolder() throws {
        try Data("x".utf8).write(to: fonts)
        XCTAssertNil(TypstProjectFonts.folder(in: root), "a file")
        try fm.removeItem(at: fonts)
        let elsewhere = root.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: fonts, withDestinationURL: elsewhere)
        XCTAssertNil(TypstProjectFonts.folder(in: root), "a link to a folder, which the core does not follow")
    }

    func testFontsPaths() {
        XCTAssertTrue(TypstProjectFonts.isFontsPath("fonts"))
        XCTAssertTrue(TypstProjectFonts.isFontsPath("fonts/a.ttf"))
        XCTAssertFalse(TypstProjectFonts.isFontsPath("fonts2/a.ttf"))
        XCTAssertFalse(TypstProjectFonts.isFontsPath("chapters/fonts/a.ttf"))
    }

    // MARK: What changed

    func testTheSignatureChangesWithTheFontsAndOnlyThem() throws {
        try fm.createDirectory(at: fonts, withIntermediateDirectories: true)
        let empty = TypstProjectFonts.signature(of: fonts)
        XCTAssertEqual(empty, "")
        try put(arial)
        let one = TypstProjectFonts.signature(of: fonts)
        XCTAssertNotEqual(one, empty)
        XCTAssertEqual(TypstProjectFonts.signature(of: fonts), one, "the same folder, the same signature")
        // Not a font, or hidden: no change.
        try Data("x".utf8).write(to: fonts.appendingPathComponent("notes.txt"))
        try put(courier, as: ".hidden.ttf")
        XCTAssertEqual(TypstProjectFonts.signature(of: fonts), one)
        // A font in a subfolder, and one with a capital extension, count.
        try put(courier, as: "Courier.TTF", in: fonts.appendingPathComponent("more"))
        let two = TypstProjectFonts.signature(of: fonts)
        XCTAssertNotEqual(two, one)
        XCTAssertTrue(two.contains("more/Courier.TTF"))
    }

    func testEveryFontExtensionCountsAndTheDateAloneChangesTheSignature() throws {
        for name in ["a.otf", "b.ttc", "c.otc"] { try put(arial, as: name) }
        let signature = TypstProjectFonts.signature(of: fonts)
        for name in ["a.otf", "b.ttc", "c.otc"] { XCTAssertTrue(signature.contains(name), name) }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: fonts.appendingPathComponent("a.otf").path)
        XCTAssertNotEqual(TypstProjectFonts.signature(of: fonts), signature, "same files, a font touched")
    }

    func testAFontThatWasReplacedChangesTheSignature() throws {
        try put(arial, as: "f.ttf")
        let before = TypstProjectFonts.signature(of: fonts)
        try fm.removeItem(at: fonts.appendingPathComponent("f.ttf"))
        try put(courier, as: "f.ttf")
        XCTAssertNotEqual(TypstProjectFonts.signature(of: fonts), before, "same name, other size")
    }

    // MARK: The engine

    func testAProjectWithoutFontsGetsTheSharedEngine() async throws {
        let provider = TypstEngineProvider()
        let shared = try await provider.engine()
        let forProject = try await provider.engine(forProjectAt: root)
        XCTAssertTrue(shared === forProject)
    }

    func testAProjectWithFontsGetsAnEngineThatHasThemAndKeepsItWhileTheFolderIsUnchanged() async throws {
        let provider = TypstEngineProvider()
        let shared = try await provider.engine()
        try put(arial)
        let first = try await provider.engine(forProjectAt: root)
        XCTAssertFalse(first === shared)
        XCTAssertGreaterThan(first.fontCount, shared.fontCount)
        let again = try await provider.engine(forProjectAt: root)
        XCTAssertTrue(first === again, "not read again while nothing changed")
        try put(courier)
        let changed = try await provider.engine(forProjectAt: root)
        XCTAssertFalse(changed === first)
        XCTAssertGreaterThan(changed.fontCount, first.fontCount)
    }

    func testAnEmptyFontsFolderStillGivesAWorkingEngine() async throws {
        try fm.createDirectory(at: fonts, withIntermediateDirectories: true)
        let engine = try await TypstEngineProvider().engine(forProjectAt: root)
        XCTAssertGreaterThan(engine.fontCount, 0)
    }

    func testOnlyAFewProjectEnginesAreKept() async throws {
        let provider = TypstEngineProvider()
        try put(arial)
        let first = try await provider.engine(forProjectAt: root)
        for extra in [courier, georgia, verdana] {
            try put(extra)
            _ = try await provider.engine(forProjectAt: root)
        }
        try fm.removeItem(at: fonts)
        try put(arial)
        let rebuilt = try await provider.engine(forProjectAt: root)
        XCTAssertFalse(first === rebuilt, "the oldest was let go once more than \(TypstEngineProvider.keptProjectEngines) were held")
    }
}
