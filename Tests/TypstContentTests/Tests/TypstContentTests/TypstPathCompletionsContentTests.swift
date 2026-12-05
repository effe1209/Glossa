import Foundation
import XCTest
@testable import TypstContent

/// The files a tab offers inside the quotes of include and image, read from the real folder.
@MainActor
final class TypstPathCompletionsContentTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("paths-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Tabelle"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        for path in ["main.typ", "logo.png", ".hidden.typ", "Tabelle/t1.typ", "Tabelle/t2.typ", "chapters/a.typ", "chapters/pic.png"] {
            try "x".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func content(project: Bool) throws -> TypstContent {
        let content = TypstContent(buffer: try TypstBuffer(contentsOf: root.appendingPathComponent("main.typ")))
        if project { content.attachProject(root: root, main: "main.typ") }
        return content
    }

    private func labels(_ content: TypstContent, _ text: String) -> [String]? {
        content.pathCompletions(text: text, caret: (text as NSString).length)?.items.map(\.label)
    }

    func testAProjectOffersItsFilesAndFolders() throws {
        let tab = try content(project: true)
        XCTAssertEqual(labels(tab, "#include \""), ["chapters/", "Tabelle/", "main.typ"], "hidden files and folders are not offered")
        XCTAssertEqual(labels(tab, "#include \"/Tabelle"), ["/Tabelle/t1.typ", "/Tabelle/t2.typ"])
        XCTAssertEqual(labels(tab, "#image(\"chapters/"), ["chapters/pic.png"])
    }

    func testPathsStartFromTheFileBeingEdited() throws {
        let tab = try content(project: true)
        XCTAssertTrue(tab.showFile("chapters/a.typ"))
        XCTAssertEqual(labels(tab, "#image(\""), ["pic.png"])
        XCTAssertEqual(labels(tab, "#include \"../Tabelle/"), ["../Tabelle/t1.typ", "../Tabelle/t2.typ"])
        XCTAssertEqual(labels(tab, "#include \"/"), ["/chapters/", "/Tabelle/", "/main.typ"])
    }

    func testASingleFileOffersTheFilesBesideIt() throws {
        let tab = try content(project: false)
        XCTAssertEqual(labels(tab, "#image(\""), ["chapters/", "Tabelle/", "logo.png"])
    }

    func testNothingIsOfferedOutsideAPathOrForAnUntitledFile() throws {
        XCTAssertNil(labels(try content(project: true), "= Title and \"quote"))
        XCTAssertNil(TypstContent(buffer: TypstBuffer(text: "")).pathCompletions(text: "#include \"", caret: 10))
    }
}
