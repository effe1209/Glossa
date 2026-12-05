import Foundation
import XCTest
@testable import TypstWorkspace

/// What the explorer can do to the files of a project, on a real temporary folder.
final class TypstFileOperationsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!
    private var outside: URL!
    private var trashed: [URL] = []

    override func setUpWithError() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("glossa-ops-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("project", isDirectory: true)
        outside = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("main".utf8).write(to: root.appendingPathComponent("main.typ"))
        try Data("a".utf8).write(to: root.appendingPathComponent("chapters/a.typ"))
        trashed = []
    }

    override func tearDown() { try? fm.removeItem(at: root.deletingLastPathComponent()) }

    private func ops() -> TypstFileOperations {
        TypstFileOperations(root: root, seams: .init(trash: { self.trashed.append($0) }))
    }

    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: ops().url(for: path).path) }

    // MARK: Names

    func testWhichNamesAreValid() {
        for good in ["a.typ", "my chapter", "Capitolo 2.typ", "é.typ", "x"] { XCTAssertTrue(TypstFileOperations.isValid(name: good), good) }
        for bad in ["", "   ", ".hidden", "a/b", "a:b", "..", String(repeating: "x", count: 256), "a\0b"] {
            XCTAssertFalse(TypstFileOperations.isValid(name: bad), bad)
        }
    }

    func testANewFileGetsTypUnlessItHasAnExtension() {
        XCTAssertEqual(TypstFileOperations.typstFileName(from: "intro"), "intro.typ")
        XCTAssertEqual(TypstFileOperations.typstFileName(from: " intro "), "intro.typ")
        XCTAssertEqual(TypstFileOperations.typstFileName(from: "refs.bib"), "refs.bib")
        XCTAssertEqual(TypstFileOperations.typstFileName(from: "a.b.typ"), "a.b.typ")
    }

    // MARK: Creating

    func testCreatingAFileInASubfolder() {
        XCTAssertEqual(try ops().create(.file, named: "intro", in: "chapters").get(), "chapters/intro.typ")
        XCTAssertEqual(try Data(contentsOf: ops().url(for: "chapters/intro.typ")), Data())
    }

    func testCreatingAtTheRootAndAFolder() {
        XCTAssertEqual(try ops().create(.file, named: "x.typ", in: "").get(), "x.typ")
        XCTAssertEqual(try ops().create(.folder, named: "images", in: "").get(), "images")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(fm.fileExists(atPath: ops().url(for: "images").path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    func testANameThatIsTakenIsRefusedAndNothingIsOverwritten() throws {
        XCTAssertEqual(ops().create(.file, named: "main", in: "").failure, .exists)
        XCTAssertEqual(try String(contentsOf: ops().url(for: "main.typ")), "main")
        XCTAssertEqual(ops().create(.folder, named: "chapters", in: "").failure, .exists)
    }

    func testCreatingRefusesBadNamesAndPlaces() {
        XCTAssertEqual(ops().create(.file, named: "a/b", in: "").failure, .invalidName)
        XCTAssertEqual(ops().create(.file, named: ".x", in: "").failure, .invalidName)
        XCTAssertEqual(ops().create(.file, named: "x", in: "../outside").failure, .outsideProject)
        XCTAssertEqual(ops().create(.file, named: "x", in: ".git").failure, .outsideProject)
        XCTAssertEqual(ops().create(.file, named: "x", in: "/etc").failure, .outsideProject)
        XCTAssertEqual(ops().create(.file, named: "x", in: "nope").failure, .missing)
        XCTAssertEqual(ops().create(.file, named: "x", in: "main.typ").failure, .missing, "a file is not a folder")
    }

    // MARK: Renaming

    func testRenamingAFileAndAFolder() {
        XCTAssertEqual(try ops().rename("chapters/a.typ", to: "b.typ").get(), "chapters/b.typ")
        XCTAssertTrue(exists("chapters/b.typ")); XCTAssertFalse(exists("chapters/a.typ"))
        XCTAssertEqual(try ops().rename("chapters", to: "parts").get(), "parts")
        XCTAssertTrue(exists("parts/b.typ"))
    }

    func testRenamingToATakenNameIsRefused() throws {
        try Data("b".utf8).write(to: ops().url(for: "chapters/b.typ"))
        XCTAssertEqual(ops().rename("chapters/a.typ", to: "b.typ").failure, .exists)
        XCTAssertEqual(try String(contentsOf: ops().url(for: "chapters/b.typ")), "b")
        XCTAssertTrue(exists("chapters/a.typ"))
    }

    func testRenamingToTheSameNameChangesNothing() {
        XCTAssertEqual(try ops().rename("main.typ", to: "main.typ").get(), "main.typ")
    }

    func testRenamingOnlyTheCaseIsAllowed() {
        XCTAssertEqual(try ops().rename("main.typ", to: "Main.typ").get(), "Main.typ")
        XCTAssertTrue(fm.contents(atPath: ops().url(for: "Main.typ").path) != nil)
    }

    func testRenamingRefusesBadInput() {
        XCTAssertEqual(ops().rename("main.typ", to: "a/b.typ").failure, .invalidName)
        XCTAssertEqual(ops().rename("", to: "x").failure, .outsideProject, "the root itself")
        XCTAssertEqual(ops().rename("../outside", to: "x").failure, .outsideProject)
        XCTAssertEqual(ops().rename("nothing.typ", to: "x.typ").failure, .missing)
    }

    // MARK: Copying

    func testDuplicatingTakesTheFreeCopyName() throws {
        XCTAssertEqual(try ops().duplicate("main.typ").get(), "main copy.typ")
        XCTAssertEqual(try ops().duplicate("main.typ").get(), "main copy 2.typ")
        XCTAssertEqual(try ops().duplicate("main copy.typ").get(), "main copy copy.typ")
        XCTAssertEqual(try String(contentsOf: ops().url(for: "main copy 2.typ")), "main")
    }

    func testDuplicatingAFolderCopiesWhatIsInside() throws {
        XCTAssertEqual(try ops().duplicate("chapters").get(), "chapters copy")
        XCTAssertTrue(exists("chapters copy/a.typ"))
    }

    func testDuplicatingAFileWithoutExtension() throws {
        try Data("x".utf8).write(to: ops().url(for: "LICENSE"))
        XCTAssertEqual(try ops().duplicate("LICENSE").get(), "LICENSE copy")
    }

    func testCopyingFilesInFromOutsideKeepsNamesOrTakesFreeOnes() throws {
        let one = outside.appendingPathComponent("pic.png"), two = outside.appendingPathComponent("main.typ")
        try Data("p".utf8).write(to: one); try Data("other".utf8).write(to: two)
        let result = ops().copy([one, two], into: "chapters")
        XCTAssertEqual(result.made, ["chapters/pic.png", "chapters/main.typ"])
        XCTAssertTrue(result.failures.isEmpty)
        let again = ops().copy([one], into: "chapters")
        XCTAssertEqual(again.made, ["chapters/pic copy.png"])
        XCTAssertEqual(try String(contentsOf: ops().url(for: "main.typ")), "main", "the project's own file is untouched")
    }

    func testCopyingFromTheProjectIntoAnotherFolder() {
        let result = ops().copy([ops().url(for: "main.typ")], into: "chapters")
        XCTAssertEqual(result.made, ["chapters/main.typ"])
    }

    func testAFolderCannotBeCopiedIntoItselfOrBelow() throws {
        try fm.createDirectory(at: ops().url(for: "chapters/sub"), withIntermediateDirectories: true)
        let result = ops().copy([ops().url(for: "chapters")], into: "chapters/sub")
        XCTAssertTrue(result.made.isEmpty)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(ops().copy([ops().url(for: "chapters")], into: "chapters").made, [])
    }

    func testCopyingReportsWhatCouldNotBeCopied() {
        let gone = outside.appendingPathComponent("gone.png")
        let hidden = outside.appendingPathComponent(".DS_Store")
        let result = ops().copy([gone, hidden], into: "")
        XCTAssertTrue(result.made.isEmpty)
        XCTAssertEqual(result.failures.map(\.1), [.missing, .invalidName])
        XCTAssertEqual(ops().copy([gone], into: "nowhere").failures.map(\.1), [.missing])
        XCTAssertEqual(ops().copy([gone], into: "..").failures.map(\.1), [.outsideProject])
    }

    // MARK: Trash

    func testTrashingHandsTheFileToTheSystemAndNothingElse() throws {
        XCTAssertNoThrow(try ops().trash("chapters/a.typ").get())
        XCTAssertEqual(trashed.map { $0.lastPathComponent }, ["a.typ"])
        XCTAssertTrue(exists("chapters/a.typ"), "the fake trash moves nothing")
    }

    func testTrashingRefusesTheRootAndPlacesOutside() {
        XCTAssertEqual(ops().trash("").failure, .outsideProject)
        XCTAssertEqual(ops().trash("../outside").failure, .outsideProject)
        XCTAssertEqual(ops().trash("nothing.typ").failure, .missing)
        XCTAssertTrue(trashed.isEmpty)
    }

    func testALinkOutOfTheProjectIsTrashedAsALinkNotFollowed() throws {
        try fm.createSymbolicLink(at: ops().url(for: "away"), withDestinationURL: outside)
        XCTAssertNoThrow(try ops().trash("away").get())
        XCTAssertEqual(trashed.map { $0.lastPathComponent }, ["away"])
    }

    func testPathsWithDotsAndSlashesAreCleaned() {
        XCTAssertEqual(try ops().rename("./chapters//a.typ", to: "z.typ").get(), "chapters/z.typ")
    }

    // MARK: Moving

    func testMovingAFileIntoAFolderKeepsItsNameAndTakesItOutOfTheOldPlace() throws {
        try fm.createDirectory(at: root.appendingPathComponent("part"), withIntermediateDirectories: true)
        XCTAssertEqual(try ops().move("chapters/a.typ", into: "part").get(), "part/a.typ")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("part/a.typ").path))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("chapters/a.typ").path))
        XCTAssertEqual(try ops().move("part/a.typ", into: "").get(), "a.typ", "to the root")
    }

    func testMovingAFolderCarriesWhatItHolds() throws {
        try fm.createDirectory(at: root.appendingPathComponent("book"), withIntermediateDirectories: true)
        XCTAssertEqual(try ops().move("chapters", into: "book").get(), "book/chapters")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("book/chapters/a.typ").path))
    }

    func testMovingIntoTheSameFolderChangesNothing() throws {
        XCTAssertEqual(try ops().move("chapters/a.typ", into: "chapters").get(), "chapters/a.typ")
        XCTAssertEqual(try ops().move("main.typ", into: "").get(), "main.typ")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("chapters/a.typ").path))
    }

    func testAMoveNeverOverwritesAndNeverGoesIntoItself() throws {
        try fm.createDirectory(at: root.appendingPathComponent("chapters/inner"), withIntermediateDirectories: true)
        try Data("other".utf8).write(to: root.appendingPathComponent("a.typ"))
        XCTAssertEqual(ops().move("chapters/a.typ", into: "").failure, .exists)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("a.typ"), encoding: .utf8), "other")
        XCTAssertEqual(ops().move("chapters", into: "chapters").failure, .failed("A folder cannot be moved into itself."))
        XCTAssertEqual(ops().move("chapters", into: "chapters/inner").failure, .failed("A folder cannot be moved into itself."))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("chapters/a.typ").path))
    }

    func testAMoveStaysInsideTheProject() throws {
        XCTAssertEqual(ops().move("chapters/a.typ", into: "../outside").failure, .outsideProject)
        XCTAssertEqual(ops().move("../outside/x", into: "chapters").failure, .outsideProject)
        XCTAssertEqual(ops().move("chapters/a.typ", into: ".hidden").failure, .outsideProject)
        XCTAssertEqual(ops().move("chapters/a.typ", into: "/").failure, .outsideProject)
        XCTAssertEqual(ops().move("chapters/missing.typ", into: "").failure, .missing)
        XCTAssertEqual(ops().move("chapters/a.typ", into: "nowhere").failure, .missing)
        XCTAssertEqual(ops().move("", into: "chapters").failure, .outsideProject)
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let f) = self { f } else { nil } }
}
