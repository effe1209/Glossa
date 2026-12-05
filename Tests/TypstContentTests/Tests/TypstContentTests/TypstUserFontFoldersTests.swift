import Foundation
import XCTest
import TypstCore
@testable import TypstContent

/// Folders of fonts added in Settings: kept across launches, shown when they are gone, and the engine made from them.
final class TypstUserFontFoldersTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private let arial = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
    private let courier = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Courier New.ttf")

    /// What the system is asked, and what it answers.
    private final class Fake {
        var grants = true
        var starts: [URL] = []
        var stops: [URL] = []
        var mints = 0
        var serial = 0
        var minted: Data? = Data("mark".utf8)
        var stale = false
        var resolvable = true
        var gone: Set<String> = []
        var readable = true
        var map: [Data: URL] = [:]

        var scope: TypstWorkspaceAccess.Scope {
            TypstWorkspaceAccess.Scope(
                start: { self.starts.append($0); return self.grants },
                stop: { self.stops.append($0) },
                mint: { url in
                    self.mints += 1; self.serial += 1
                    guard let data = self.minted else { return nil }
                    let tagged = data + Data(url.path.utf8) + Data(String(self.serial).utf8)
                    self.map[tagged] = url
                    return tagged
                },
                resolve: { data in
                    guard self.resolvable, let url = self.map[data] else { return nil }
                    return (url, self.stale)
                },
                exists: { !self.gone.contains($0.path) && FileManager.default.fileExists(atPath: $0.path) },
                isReadable: { _ in self.readable })
        }
    }

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("glossa-uff-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        suite = "glossa.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        try? fm.removeItem(at: base)
        defaults.removePersistentDomain(forName: suite)
    }

    private func folder(_ name: String, fonts: [URL] = []) throws -> URL {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        for font in fonts { try fm.copyItem(at: font, to: url.appendingPathComponent(font.lastPathComponent)) }
        return url
    }

    private func make(_ fake: Fake) -> TypstUserFontFolders { TypstUserFontFolders(defaults: defaults, scope: fake.scope) }

    // MARK: Adding and removing

    func testNothingIsAddedAtFirst() {
        let list = make(Fake())
        XCTAssertEqual(list.folders(), [])
        XCTAssertEqual(list.fonts(), .none)
    }

    func testAddingAFolderListsItAndHoldsItsPermission() throws {
        let fake = Fake()
        let list = make(fake)
        let url = try folder("A")
        XCTAssertTrue(list.add(url))
        XCTAssertEqual(list.folders().map(\.status), [.available])
        XCTAssertEqual(list.folders().first?.url.lastPathComponent, "A")
        XCTAssertEqual(fake.starts.count, 1, "opened once, kept")
        XCTAssertTrue(fake.stops.isEmpty)
        XCTAssertEqual(fake.mints, 1)
    }

    func testTheSameFolderIsNotAddedTwiceEvenByAnotherPath() throws {
        let list = make(Fake())
        let url = try folder("A")
        XCTAssertTrue(list.add(url))
        XCTAssertFalse(list.add(url))
        XCTAssertFalse(list.add(url.appendingPathComponent("../A")), "the same place written differently")
        XCTAssertEqual(list.folders().count, 1)
    }

    func testFoldersKeepTheOrderTheyWereAddedIn() throws {
        let list = make(Fake())
        list.add(try folder("B")); list.add(try folder("A")); list.add(try folder("C"))
        XCTAssertEqual(list.folders().map(\.url.lastPathComponent), ["B", "A", "C"])
    }

    func testRemovingGivesThePermissionBackAndForgetsTheFolder() throws {
        let fake = Fake()
        let list = make(fake)
        let url = try folder("A")
        list.add(url); list.add(try folder("B"))
        list.remove(path: url.path)
        XCTAssertEqual(list.folders().map(\.url.lastPathComponent), ["B"])
        XCTAssertEqual(fake.stops.count, 1)
        XCTAssertEqual(fake.stops.first?.lastPathComponent, "A")
    }

    func testRemovingAFolderThatIsNotThereDoesNothing() throws {
        let fake = Fake()
        let list = make(fake)
        list.add(try folder("A"))
        list.remove(path: base.appendingPathComponent("nope").path)
        XCTAssertEqual(list.folders().count, 1)
        XCTAssertTrue(fake.stops.isEmpty)
    }

    func testAddingAndRemovingTellOpenTabs() throws {
        let list = make(Fake())
        var heard = 0
        let token = NotificationCenter.default.addObserver(forName: TypstUserFontFolders.changedNotification, object: nil, queue: nil) { _ in heard += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        let url = try folder("A")
        list.add(url)
        XCTAssertEqual(heard, 1)
        list.add(url)
        XCTAssertEqual(heard, 1, "nothing changed")
        list.remove(path: url.path)
        XCTAssertEqual(heard, 2)
    }

    // MARK: Across launches

    func testTheListSurvivesALaunchAndOpensThePermissionAgain() throws {
        let fake = Fake()
        let url = try folder("A")
        make(fake).add(url)
        fake.starts.removeAll()
        let second = make(fake)
        XCTAssertEqual(second.folders().map(\.status), [.available])
        XCTAssertEqual(fake.starts.count, 1, "opened again from the bookmark")
        _ = second.folders()
        XCTAssertEqual(fake.starts.count, 1, "and then kept")
    }

    func testAStaleBookmarkIsReplacedByAFreshOne() throws {
        let fake = Fake()
        let url = try folder("A")
        make(fake).add(url)
        let before = defaults.data(forKey: TypstUserFontFolders.storageKey)
        fake.stale = true
        fake.mints = 0
        _ = make(fake).folders()
        XCTAssertEqual(fake.mints, 1)
        let after = defaults.data(forKey: TypstUserFontFolders.storageKey)
        XCTAssertNotEqual(after, before, "the fresh bookmark is stored")
        fake.stale = false
        fake.mints = 0
        _ = make(fake).folders()
        XCTAssertEqual(fake.mints, 0, "the fresh one is good")
        XCTAssertEqual(defaults.data(forKey: TypstUserFontFolders.storageKey), after, "and left as it is")
    }

    func testAFolderThatWentIsKeptAndShownAsMissing() throws {
        let fake = Fake()
        let url = try folder("A")
        let list = make(fake)
        list.add(url)
        try fm.removeItem(at: url)
        XCTAssertEqual(list.folders().map(\.status), [.missing], "while the app runs")
        XCTAssertEqual(make(fake).folders().map(\.status), [.missing], "after a launch")
        XCTAssertEqual(list.fonts(), .none, "and left out of what the compiler reads")
    }

    func testALostPermissionIsShownAsNeedingIt() throws {
        let fake = Fake()
        let url = try folder("A")
        make(fake).add(url)
        fake.grants = false
        fake.readable = false
        XCTAssertEqual(make(fake).folders().map(\.status), [.needsPermission])
    }

    func testABookmarkThatCannotBeResolvedIsShownAsMissing() throws {
        let fake = Fake()
        make(fake).add(try folder("A"))
        fake.resolvable = false
        XCTAssertEqual(make(fake).folders().map(\.status), [.missing])
    }

    func testWithoutABookmarkThePathItselfIsUsed() throws {
        let fake = Fake()
        fake.minted = nil
        let url = try folder("A")
        make(fake).add(url)
        XCTAssertEqual(make(fake).folders().map(\.status), [.available])
        fake.readable = false
        XCTAssertEqual(make(fake).folders().map(\.status), [.needsPermission])
        try fm.removeItem(at: url)
        XCTAssertEqual(make(fake).folders().map(\.status), [.missing])
    }

    // MARK: What the compiler gets

    func testOnlyUsableFoldersAreGivenToTheCompiler() throws {
        let fake = Fake()
        let list = make(fake)
        let a = try folder("A", fonts: [arial]), b = try folder("B")
        list.add(a); list.add(b)
        try fm.removeItem(at: b)
        let fonts = list.fonts()
        XCTAssertEqual(fonts.folders.map(\.lastPathComponent), ["A"])
    }

    func testTheSignatureChangesWithTheFoldersAndWhatTheyHold() throws {
        let list = make(Fake())
        let a = try folder("A", fonts: [arial])
        list.add(a)
        let one = list.fonts().signature
        XCTAssertFalse(one.isEmpty)
        XCTAssertEqual(list.fonts().signature, one, "same while nothing changes")
        try fm.copyItem(at: courier, to: a.appendingPathComponent("Courier New.ttf"))
        let two = list.fonts().signature
        XCTAssertNotEqual(two, one, "a font added to the folder")
        list.add(try folder("B", fonts: [arial]))
        XCTAssertNotEqual(list.fonts().signature, two, "a folder added")
    }

    // MARK: The engine

    func testTheEngineHasTheFontsOfTheFoldersAndIsMadeAgainWhenTheyChange() async throws {
        let provider = TypstEngineProvider()
        let plain = try await provider.engine()
        let list = make(Fake())
        list.add(try folder("A", fonts: [arial]))
        let withFolder = try await provider.engine(userFonts: list.fonts())
        XCTAssertFalse(withFolder === plain)
        XCTAssertGreaterThan(withFolder.fontCount, plain.fontCount)
        let again = try await provider.engine(userFonts: list.fonts())
        XCTAssertTrue(again === withFolder, "kept while nothing changes")
        let back = try await provider.engine(userFonts: .none)
        XCTAssertEqual(back.fontCount, plain.fontCount, "without the folder the fonts are the plain ones again")
    }

    func testAProjectEngineHasBothItsOwnFontsAndTheFoldersOnes() async throws {
        let provider = TypstEngineProvider()
        let root = try folder("Project", fonts: [])
        let own = root.appendingPathComponent("fonts", isDirectory: true)
        try fm.createDirectory(at: own, withIntermediateDirectories: true)
        try fm.copyItem(at: courier, to: own.appendingPathComponent("Courier New.ttf"))
        let list = make(Fake())
        list.add(try folder("A", fonts: [arial]))
        let ownOnly = try await provider.engine(forProjectAt: root)
        let both = try await provider.engine(forProjectAt: root, userFonts: list.fonts())
        XCTAssertGreaterThan(both.fontCount, ownOnly.fontCount)
        let again = try await provider.engine(forProjectAt: root, userFonts: list.fonts())
        XCTAssertTrue(again === both)
    }

    func testAProjectWithoutFontsStillGetsTheFoldersFonts() async throws {
        let provider = TypstEngineProvider()
        let root = try folder("Project")
        let list = make(Fake())
        list.add(try folder("A", fonts: [arial]))
        let plain = try await provider.engine(forProjectAt: root)
        let withFolder = try await provider.engine(forProjectAt: root, userFonts: list.fonts())
        XCTAssertGreaterThan(withFolder.fontCount, plain.fontCount)
    }
}
