import Foundation
import XCTest
@testable import TypstEditor

/// File names offered inside the quotes of include, image and bibliography.
final class TypstPathCompletionsTests: XCTestCase {
    private typealias E = TypstPathCompletions.Entry

    /// main.typ, refs.bib, logo.png, Tabelle/{t1.typ,t2.typ,dati.csv}, chapters/{a.typ,b.typ,images/{p.png}}
    private let tree: [String: [E]] = [
        "": [E(name: "main.typ", isFolder: false), E(name: "refs.bib", isFolder: false), E(name: "logo.png", isFolder: false),
             E(name: "Tabelle", isFolder: true), E(name: "chapters", isFolder: true)],
        "Tabelle": [E(name: "t1.typ", isFolder: false), E(name: "t2.typ", isFolder: false), E(name: "dati.csv", isFolder: false)],
        "chapters": [E(name: "b.typ", isFolder: false), E(name: "a.typ", isFolder: false), E(name: "images", isFolder: true)],
        "chapters/images": [E(name: "p.png", isFolder: false)],
    ]

    private func outcome(_ text: String, directory: String = "") -> TypstPathCompletions.Outcome {
        let caret = (text as NSString).length
        return TypstPathCompletions.outcome(text: text, caret: caret, directory: directory, entries: { self.tree[$0] ?? [] })
    }

    private func labels(_ text: String, directory: String = "") -> [String]? {
        if case .options(let result) = outcome(text, directory: directory) { return result?.items.map(\.label) }
        return nil
    }

    // MARK: Where it applies

    func testItAppliesInsideTheQuotesOfThePathFunctions() {
        XCTAssertNotNil(labels("#include \""))
        XCTAssertNotNil(labels("#image(\""))
        XCTAssertNotNil(labels("#figure(image(\"lo"))
        XCTAssertNotNil(labels("#bibliography(\""))
        XCTAssertNotNil(labels("  #import \"a"))
        XCTAssertNotNil(labels("#csv( \""))
    }

    func testItDoesNotApplyElsewhere() {
        XCTAssertEqual(outcome("Some text \"quoted"), .notAPath)
        XCTAssertEqual(outcome("#include"), .notAPath, "no quote yet")
        XCTAssertEqual(outcome("#image(\"logo.png\", alt: \"de"), .notAPath, "the second string is not the path")
        XCTAssertEqual(outcome("#link(\"https://x"), .notAPath)
        XCTAssertEqual(outcome("#myinclude \"x"), .notAPath, "a longer name is not include")
        XCTAssertEqual(outcome("#include \"a.typ\" and \"x"), .notAPath, "a closed string, then a new one")
    }

    func testAClosedStringBeforeTheFunctionNameDoesNotOpenOne() {
        XCTAssertEqual(outcome("\"say include \"x"), .notAPath, "the two quotes pair up; nothing is open")
    }

    func testAQuoteInAnEarlierLineDoesNotCount() {
        XCTAssertEqual(outcome("#include \"a\n text \"b"), .notAPath)
    }

    func testAnEscapedQuoteDoesNotCloseTheString() {
        XCTAssertNotEqual(outcome(#"#image("a\"b"#), .notAPath)
        XCTAssertEqual(outcome(#"#image("a\" b" and "c"#), .notAPath, "closed after the escaped quote")
    }

    // MARK: What is offered

    func testTheRootListsFoldersFirstAndOnlyWhatTheFunctionCanUse() {
        XCTAssertEqual(labels("#include \""), ["chapters/", "Tabelle/", "main.typ"])
        XCTAssertEqual(labels("#image(\""), ["chapters/", "Tabelle/", "logo.png"])
        XCTAssertEqual(labels("#bibliography(\""), ["chapters/", "Tabelle/", "refs.bib"])
        XCTAssertEqual(labels("#read(\"")?.count, 5, "read takes any file")
    }

    func testTheNameTypedFiltersByItsStart() {
        XCTAssertEqual(labels("#include \"ma"), ["main.typ"])
        XCTAssertEqual(labels("#include \"MA"), ["main.typ"], "ignoring case")
    }

    func testThePrefixIgnoresCaseBeforeFallingBackToContains() {
        XCTAssertEqual(labels("#read(\"Tabelle/T"), ["Tabelle/t1.typ", "Tabelle/t2.typ"], "dati.csv contains a t but does not start with one")
    }

    func testWhenNothingStartsWithItNamesThatContainIt() {
        XCTAssertEqual(labels("#include \"ain"), ["main.typ"])
    }

    func testNothingMatchingOffersNothing() {
        XCTAssertEqual(outcome("#include \"zzz"), .options(nil))
    }

    func testTheCompletionReplacesTheTypedPathFromWhereItStarts() {
        let text = "#include \"cha"
        guard case .options(let result?) = outcome(text) else { return XCTFail() }
        XCTAssertEqual(result.from, ("#include \"" as NSString).length)
    }

    // MARK: Folders

    func testAFolderNamedInFullShowsWhatIsInsideIt() {
        XCTAssertEqual(labels("#include \"/Tabelle"), ["/Tabelle/t1.typ", "/Tabelle/t2.typ"])
        XCTAssertEqual(labels("#include \"Tabelle"), ["Tabelle/t1.typ", "Tabelle/t2.typ"])
        XCTAssertEqual(labels("#include \"tabelle"), ["Tabelle/t1.typ", "Tabelle/t2.typ"], "the folder keeps its own spelling")
    }

    func testAPathWithASlashListsThatFolder() {
        XCTAssertEqual(labels("#include \"Tabelle/"), ["Tabelle/t1.typ", "Tabelle/t2.typ"])
        XCTAssertEqual(labels("#include \"Tabelle/t2"), ["Tabelle/t2.typ"])
        XCTAssertEqual(labels("#csv(\"/Tabelle/"), ["/Tabelle/dati.csv"])
    }

    func testAFolderThatHoldsNothingUsableStaysOnTheList() {
        XCTAssertEqual(labels("#include \"/chapters/images"), ["/chapters/images/"])
    }

    func testRelativePathsStartFromTheFileBeingEdited() {
        XCTAssertEqual(labels("#include \"", directory: "chapters"), ["images/", "a.typ", "b.typ"])
        XCTAssertEqual(labels("#image(\"images/", directory: "chapters"), ["images/p.png"])
        XCTAssertEqual(labels("#image(\"/", directory: "chapters"), ["/chapters/", "/Tabelle/", "/logo.png"], "a slash starts at the root")
    }

    func testDotDotGoesUpAndNeverOutOfTheProject() {
        XCTAssertEqual(labels("#include \"../Tabelle/", directory: "chapters"), ["../Tabelle/t1.typ", "../Tabelle/t2.typ"])
        XCTAssertEqual(labels("#include \"../", directory: "chapters")?.first, "../chapters/")
        XCTAssertEqual(outcome("#include \"../", directory: ""), .options(nil))
        XCTAssertEqual(outcome("#include \"/../", directory: "chapters"), .options(nil))
    }

    func testAFolderThatIsNotThereOffersNothing() {
        XCTAssertEqual(outcome("#include \"nowhere/"), .options(nil))
    }

    func testFolderFilesAreOrderedTheWayFinderDoes() {
        let many: [String: [E]] = ["": ["a10.typ", "a2.typ", "a1.typ"].map { E(name: $0, isFolder: false) }]
        let result = TypstPathCompletions.outcome(text: "#include \"a", caret: 11, directory: "", entries: { many[$0] ?? [] })
        guard case .options(let found?) = result else { return XCTFail() }
        XCTAssertEqual(found.items.map(\.label), ["a1.typ", "a2.typ", "a10.typ"])
    }

    func testTheItemsAreMarkedAsPaths() {
        guard case .options(let result?) = outcome("#include \"") else { return XCTFail() }
        XCTAssertTrue(result.items.allSatisfy { $0.kind == "path" })
        XCTAssertEqual(result.items.map(\.detail), ["Folder", "Folder", "Typst file"])
    }

    func testResolve() {
        XCTAssertEqual(TypstPathCompletions.resolve("a/b", "../c"), "a/c")
        XCTAssertEqual(TypstPathCompletions.resolve("a", "./b/./c"), "a/b/c")
        XCTAssertNil(TypstPathCompletions.resolve("a", "../../x"))
        XCTAssertEqual(TypstPathCompletions.resolve("", ""), "")
    }
}
