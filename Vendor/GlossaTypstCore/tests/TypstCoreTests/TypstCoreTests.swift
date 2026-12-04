import Foundation
import Testing
@testable import TypstCore

/// A temporary project folder, removed when the test ends.
private final class Project {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("glossa-typstcore-swift-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ path: String, _ text: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
}

private let page = "#set page(width: 10cm, height: 6cm, margin: 1cm)\n"

private func makeWorld(_ project: Project, engine: TypstEngine? = nil) throws -> TypstWorld {
    try (engine ?? TypstEngine()).makeWorld(root: project.url, main: "main.typ")
}

/// The text a byte range covers, read from UTF-8 bytes as the core reports them.
private func slice(_ text: String, _ location: TypstLocation) -> String {
    let bytes = Array(text.utf8)
    return String(decoding: bytes[location.start..<location.end], as: UTF8.self)
}

@Suite("TypstCore")
struct TypstCoreTests {
    // MARK: Versions and the engine

    @Test func reportsTheVersionsItWasBuiltWith() {
        #expect(TypstCore.typstVersion == "0.15.1")
        #expect(TypstCore.abiVersion == 1)
    }

    @Test func anEngineHasFontsAndAMissingFontFolderIsSkipped() throws {
        let plain = try TypstEngine().fontCount
        #expect(plain > 0)
        let missing = URL(fileURLWithPath: "/no/such/font/folder")
        #expect(try TypstEngine(config: .init(fontDirectories: [missing])).fontCount == plain)
    }

    @Test func packagesNeedACacheFolder() {
        #expect(throws: TypstError.invalidArgument("packages need a cache folder")) {
            try TypstEngine(config: .init(allowsNetwork: true))
        }
        #expect(throws: TypstError.invalidArgument("packages need a cache folder")) {
            try TypstEngine(config: .init(localPackagesDirectory: URL(fileURLWithPath: "/tmp")))
        }
    }

    // MARK: Compiling

    @Test func aDocumentCompilesFromMemoryAndTheGenerationComesBack() throws {
        let project = try Project()
        let world = try makeWorld(project)
        try world.setOverlay(path: "main.typ", text: "\(page)= Hello\nFrom memory, with é and 😀.\n")
        let output = try world.compile(generation: 41)
        #expect(output.generation == 41)
        #expect(output.pageCount == 1)
        #expect(output.diagnostics.isEmpty)
        #expect(!output.hasErrors)
        #expect(output.pdf?.prefix(5) == Data("%PDF-".utf8))
        #expect(output.duration > .zero)
        #expect(!FileManager.default.fileExists(atPath: project.url.appendingPathComponent("main.typ").path),
                "an overlay is never written to disk")
    }

    @Test func aDocumentWithErrorsIsAResultNotAnException() throws {
        let project = try Project()
        let world = try makeWorld(project)
        try world.setOverlay(path: "main.typ", text: "= Title\n#let x = (1, 2\n")
        let output = try world.compile(generation: 1)
        #expect(output.pdf == nil)
        #expect(output.pageCount == 0)
        #expect(output.hasErrors)
        #expect(output.diagnostics.first?.message == "unclosed delimiter")
    }

    @Test func overlaysDiskAndTheMainFileChangeWhatCompiles() throws {
        let project = try Project()
        try project.write("main.typ", "\(page)On disk")
        try project.write("other.typ", "\(page)Other\n#pagebreak()\nTwo pages")
        let world = try makeWorld(project)
        #expect(try world.compile(generation: 1).pageCount == 1)

        try world.setOverlay(path: "main.typ", text: "\(page)Edited\n#pagebreak()\nTwo now")
        #expect(try world.compile(generation: 2).pageCount == 2)
        try world.removeOverlay(path: "main.typ")
        #expect(try world.compile(generation: 3).pageCount == 1)

        try project.write("main.typ", "\(page)Changed\n#pagebreak()\n#pagebreak()\nThree")
        #expect(try world.compile(generation: 4).pageCount == 1, "cached until told")
        try world.invalidate(path: "main.typ")
        #expect(try world.compile(generation: 5).pageCount == 3)

        try world.setMain("other.typ")
        #expect(try world.compile(generation: 6).pageCount == 2)
    }

    @Test func aWorldKeepsWorkingAfterItsEngineReferenceIsGone() throws {
        let project = try Project()
        var engine: TypstEngine? = try TypstEngine()
        let world = try makeWorld(project, engine: engine)
        engine = nil
        try world.setOverlay(path: "main.typ", text: "= Still here")
        #expect(try world.compile(generation: 1).pageCount == 1)
    }

    @Test func differentWorldsCompileInParallel() async throws {
        let engine = try TypstEngine()
        let projects = try (0..<4).map { _ in try Project() }
        let worlds = try projects.map { try makeWorld($0, engine: engine) }
        for (index, world) in worlds.enumerated() {
            try world.setOverlay(path: "main.typ", text: "\(page)World \(index)\n" + String(repeating: "#pagebreak()\nMore\n", count: index))
        }
        let pages = await withTaskGroup(of: (Int, Int).self) { group in
            for (index, world) in worlds.enumerated() {
                group.addTask { (index, (try? world.compile(generation: UInt64(index)).pageCount) ?? -1) }
            }
            var result = [Int: Int]()
            for await (index, count) in group { result[index] = count }
            return result
        }
        #expect(pages == [0: 1, 1: 2, 2: 3, 3: 4])
    }

    // MARK: Diagnostics

    @Test func diagnosticPositionsAreUTF8BytesThatSliceTheSource() throws {
        let source = "// è😀 café\n#let a = 1 + \"x\"\n"
        let project = try Project()
        let world = try makeWorld(project)
        try world.setOverlay(path: "main.typ", text: source)
        let diagnostic = try #require(try world.compile(generation: 1).diagnostics.first)
        let location = try #require(diagnostic.location)
        #expect(location.file == "main.typ")
        #expect(location.isInProject)
        #expect(slice(source, location) == "1 + \"x\"")
        // In bytes, not characters: more of them come before the error than there are characters.
        let before = source.utf8.index(source.utf8.startIndex, offsetBy: location.start)
        #expect(location.start > source[..<before].count)
        #expect(diagnostic.severity == .error)
    }

    @Test func warningsHintsAndTracesAreDecoded() throws {
        let project = try Project()
        try project.write("chapters/one.typ", "Chapter one\n#let broken = 1 + \"two\"\n")
        let world = try makeWorld(project)
        try world.setOverlay(path: "main.typ", text: "= Book\n#include \"chapters/one.typ\"\n")
        let error = try #require(try world.compile(generation: 1).diagnostics.first)
        #expect(error.location?.file == "chapters/one.typ")
        let step = try #require(error.trace.first)
        #expect(step.message.contains("while including"))
        #expect(step.location?.file == "main.typ")

        try world.setOverlay(path: "main.typ", text: "#set text(font: \"NoSuchFontFamily\")\nStill compiles.\n")
        let output = try world.compile(generation: 2)
        #expect(output.pdf != nil)
        #expect(output.diagnostics.map(\.severity) == [.warning])
        #expect(!output.hasErrors)
    }

    @Test func aProblemInsideAPackageNamesThePackage() throws {
        let project = try Project()
        let cache = try Project()
        try cache.write("preview/demo/1.0.0/typst.toml", "[package]\nname = \"demo\"\nversion = \"1.0.0\"\nentrypoint = \"lib.typ\"\n")
        try cache.write("preview/demo/1.0.0/lib.typ", "#let boom() = 1 + \"x\"\n")
        let engine = try TypstEngine(config: .init(packageCacheDirectory: cache.url))
        let world = try makeWorld(project, engine: engine)
        try world.setOverlay(path: "main.typ", text: "#import \"@preview/demo:1.0.0\": boom\n#boom()\n")
        let location = try #require(try world.compile(generation: 1).diagnostics.first?.location)
        #expect(location.package == "@preview/demo:1.0.0")
        #expect(location.file == "lib.typ")
        #expect(!location.isInProject)
    }

    @Test func aMissingPackageOfflineSaysSo() throws {
        let project = try Project()
        let cache = try Project()
        let engine = try TypstEngine(config: .init(packageCacheDirectory: cache.url, allowsNetwork: false))
        let world = try makeWorld(project, engine: engine)
        try world.setOverlay(path: "main.typ", text: "#import \"@preview/absent:1.0.0\": x\n")
        let message = try #require(try world.compile(generation: 1).diagnostics.first?.message)
        #expect(message.contains("offline mode"), "\(message)")
    }

    // MARK: Highlighting

    @Test func highlightingNeedsNoEngineAndSpansAreBytes() throws {
        let text = "é😀 *é* #let x = 1 // note"
        let spans = try TypstSyntax.highlight(text)
        let bytes = Array(text.utf8)
        func covered(_ span: TypstHighlightSpan) -> String { String(decoding: bytes[span.start..<span.end], as: UTF8.self) }
        #expect(spans.map(covered) == ["*é*", "#let", "=", "1", "// note"])
        #expect(spans.map(\.tag) == [.strong, .keyword, .operator, .number, .comment])
        #expect(try TypstSyntax.highlight("").isEmpty)
    }

    @Test func aRangeGivesTheSpansInItCutToIt() throws {
        let text = "// aaa bbb ccc"
        #expect(try TypstSyntax.highlight(text, bytes: 4..<9) == [TypstHighlightSpan(start: 4, end: 9, tag: .comment)])
        #expect(try TypstSyntax.highlight(text, bytes: 100..<200).isEmpty)
    }

    // MARK: Jumping

    @Test func cursorToPreviewAndClickBackToTheSource() throws {
        let project = try Project()
        let world = try makeWorld(project)
        let source = "\(page)First line\n\nSecond paragraph is here\n"
        try world.setOverlay(path: "main.typ", text: source)

        #expect(try world.previewPositions(file: "main.typ", byteOffset: 60).isEmpty, "nothing compiled yet")
        #expect(try world.jump(fromClickOnPage: 1, x: 50, y: 50) == nil)

        _ = try world.compile(generation: 1)
        let second = try #require(source.range(of: "Second")).lowerBound
        let byteOffset = source.utf8.distance(from: source.utf8.startIndex, to: second)
        let position = try #require(try world.previewPositions(file: "main.typ", byteOffset: byteOffset).first)
        #expect(position.page == 1)

        let jump = try #require(try world.jump(fromClickOnPage: position.page, x: position.x + 1, y: position.y - 2))
        guard case .source(let file, let package, let landed) = jump else {
            Issue.record("expected a source position, got \(jump)")
            return
        }
        #expect(file == "main.typ" && package == nil)
        // The preview remembers where a line of text began, so it lands on that line.
        #expect((byteOffset...(byteOffset + "Second paragraph is here".utf8.count)).contains(landed), "landed at \(landed)")
    }

    @Test func clicksAndOffsetsThatLeadNowhereAreNilOrEmpty() throws {
        let project = try Project()
        let world = try makeWorld(project)
        try world.setOverlay(path: "main.typ", text: "\(page)Some text\n")
        _ = try world.compile(generation: 1)
        #expect(try world.jump(fromClickOnPage: 1, x: 2, y: 2) == nil, "a margin")
        #expect(try world.jump(fromClickOnPage: 0, x: 30, y: 30) == nil)
        #expect(try world.jump(fromClickOnPage: -3, x: 30, y: 30) == nil)
        #expect(try world.jump(fromClickOnPage: 9, x: 30, y: 30) == nil)
        #expect(try world.jump(fromClickOnPage: 1, x: .nan, y: 30) == nil)
        #expect(try world.previewPositions(file: "main.typ", byteOffset: -1).isEmpty)
        #expect(try world.previewPositions(file: "main.typ", byteOffset: 1_000_000).isEmpty)
        #expect(try world.previewPositions(file: "nowhere.typ", byteOffset: 0).isEmpty)
    }

    // MARK: Errors

    @Test func refusedCallsThrowTypedErrors() throws {
        let project = try Project()
        let world = try makeWorld(project)
        #expect(throws: TypstError.self) { try world.setOverlay(path: "../outside.typ", text: "x") }
        do {
            try world.setMain("dir\\file.typ")
            Issue.record("a backslash path should be refused")
        } catch let error as TypstError {
            guard case .invalidArgument = error else { Issue.record("wrong error: \(error)"); return }
        }
        do {
            _ = try TypstEngine().makeWorld(root: URL(fileURLWithPath: "/no/such/project"), main: "main.typ")
            Issue.record("a missing folder should be refused")
        } catch let error as TypstError {
            guard case .io(let message) = error else { Issue.record("wrong error: \(error)"); return }
            #expect(message.contains("/no/such/project"))
        }
    }

    @Test func emptyAndUnicodeTextRoundTrips() throws {
        let project = try Project()
        let world = try makeWorld(project)
        try world.setOverlay(path: "main.typ", text: "")
        #expect(try world.compile(generation: 1).pdf != nil)
        try world.setOverlay(path: "main.typ", text: "日本語 é 😀 \u{0}")
        _ = try world.compile(generation: 2)
    }

    // MARK: Completing

    /// Completions at the `|` of `fixture`, which is the unsaved text of the file.
    private func completions(_ fixture: String, explicit: Bool = false) throws -> TypstCompletions? {
        let project = try Project()
        let world = try makeWorld(project)
        let marker = try #require(fixture.firstIndex(of: "|"))
        let text = fixture.replacingOccurrences(of: "|", with: "")
        let offset = fixture[..<marker].utf8.count
        try world.setOverlay(path: "main.typ", text: text)
        return try world.completions(file: "main.typ", byteOffset: offset, explicit: explicit)
    }

    @Test func functionsAreOfferedAfterAHashWithTheirReplacementRange() throws {
        let found = try #require(try completions("#hea|"))
        #expect(found.fromByteOffset == 1)
        let heading = try #require(found.items.first { $0.label == "heading" })
        #expect(heading.kind == "func")
        #expect(found.items.allSatisfy { $0.label.lowercased().contains("hea") })
    }

    @Test func parametersAreOfferedInsideACall() throws {
        let found = try #require(try completions("#text(si|)"))
        #expect(found.items.contains { $0.label == "size" && $0.kind == "param" })
    }

    @Test func mathOffersFunctionsAndSymbols() throws {
        let functions = try #require(try completions("$ fra| $"))
        #expect(functions.items.contains { $0.label == "frac" })
        let symbols = try #require(try completions("$ arro| $"))
        let arrow = try #require(symbols.items.first { $0.kind == "symbol" })
        #expect(arrow.symbol?.isEmpty == false)
    }

    @Test func positionsAreBytesNotCharacters() throws {
        // `é` and the emoji take 2 and 4 bytes: the replacement range still starts right after the #.
        let found = try #require(try completions("é😀 #hea|"))
        #expect(found.fromByteOffset == "é😀 #".utf8.count)
    }

    @Test func plainTextAndBadOffsetsOfferNothing() throws {
        #expect(try completions("just words|")?.items.isEmpty ?? true)
        let project = try Project()
        let world = try makeWorld(project)
        try world.setOverlay(path: "main.typ", text: "#hea")
        #expect(try world.completions(file: "main.typ", byteOffset: 999) == nil)
        #expect(try world.completions(file: "main.typ", byteOffset: -1) == nil)
    }
}
