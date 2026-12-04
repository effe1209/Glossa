import Foundation
import XCTest
@testable import TypstContent
@testable import TypstCore

private let pdf = Data("%PDF-1.7\nfake but it begins like one\n%%EOF\n".utf8)

private func diagnostic(_ severity: TypstDiagnostic.Severity, _ message: String) -> TypstDiagnostic {
    TypstDiagnostic(severity: severity, message: message, location: nil, hints: [], trace: [])
}

private func output(pdf: Data? = pdf, pages: Int = 2, _ diagnostics: [TypstDiagnostic] = []) -> TypstCompileOutput {
    TypstCompileOutput(generation: 0, pdf: pdf, pageCount: pages, diagnostics: diagnostics, duration: .zero)
}

/// T5.4: what is written and how.
final class TypstPDFExporterTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = fm.temporaryDirectory.appendingPathComponent("glossa-pdfexport-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try? fm.removeItem(at: folder)
    }

    private var contents: [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    // MARK: Names

    func testTheNameIsTheDocumentsWithPDFAdded() {
        XCTAssertEqual(TypstPDFExporter.fileName(for: "Thesis"), "Thesis.pdf")
        XCTAssertEqual(TypstPDFExporter.fileName(for: "Thesis.pdf"), "Thesis.pdf")
        XCTAssertEqual(TypstPDFExporter.fileName(for: "Thesis.PDF"), "Thesis.pdf")
        XCTAssertEqual(TypstPDFExporter.fileName(for: "  My notes  "), "My notes.pdf")
        XCTAssertEqual(TypstPDFExporter.fileName(for: "a/b:c"), "a-b-c.pdf")
        XCTAssertEqual(TypstPDFExporter.fileName(for: "città 😀"), "città 😀.pdf")
        XCTAssertEqual(TypstPDFExporter.fileName(for: ""), "Untitled.pdf")
        XCTAssertEqual(TypstPDFExporter.fileName(for: " .pdf"), "Untitled.pdf")
    }

    // MARK: Writing

    func testItWritesANewFile() throws {
        let url = folder.appendingPathComponent("a.pdf")
        try TypstPDFExporter.export(pdf, to: url)
        XCTAssertEqual(try Data(contentsOf: url), pdf)
        XCTAssertEqual(contents, ["a.pdf"], "no temporary file is left beside it")
    }

    func testItReplacesAFileThatIsThere() throws {
        let url = folder.appendingPathComponent("a.pdf")
        try Data("%PDF-old".utf8).write(to: url)
        try TypstPDFExporter.export(pdf, to: url)
        XCTAssertEqual(try Data(contentsOf: url), pdf)
        XCTAssertEqual(contents, ["a.pdf"])
    }

    func testAFileThatIsThereKeepsItsPermissions() throws {
        let url = folder.appendingPathComponent("a.pdf")
        try Data("%PDF-old".utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        try TypstPDFExporter.export(pdf, to: url)
        let mode = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode & 0o777, 0o640)
    }

    func testWhatIsNotAPDFIsRefusedAndNothingIsTouched() throws {
        let url = folder.appendingPathComponent("a.pdf")
        try Data("%PDF-old".utf8).write(to: url)
        XCTAssertThrowsError(try TypstPDFExporter.export(Data("<html>".utf8), to: url)) {
            XCTAssertEqual($0 as? TypstPDFExporter.ExportError, .notAPDF)
        }
        XCTAssertThrowsError(try TypstPDFExporter.export(Data(), to: folder.appendingPathComponent("b.pdf")))
        XCTAssertEqual(try String(contentsOf: url), "%PDF-old")
        XCTAssertEqual(contents, ["a.pdf"], "and no file was made for the empty one")
    }

    /// The point of the task: a write that cannot finish leaves the old PDF as it was.
    func testAnExportThatCannotFinishLeavesTheOldFileWholeAndNoStrayFile() throws {
        let url = folder.appendingPathComponent("a.pdf")
        try Data("%PDF-old but complete".utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)   // nothing can be made or replaced here
        XCTAssertThrowsError(try TypstPDFExporter.export(pdf, to: url))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertEqual(try String(contentsOf: url), "%PDF-old but complete", "the old PDF is whole")
        XCTAssertEqual(contents, ["a.pdf"], "no half-written or temporary file beside it")
    }

    func testAnExportThatCannotFinishMakesNoFileWhereThereWasNone() throws {
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        XCTAssertThrowsError(try TypstPDFExporter.export(pdf, to: folder.appendingPathComponent("new.pdf")))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertEqual(contents, [])
    }

    // MARK: When there is no PDF

    func testAPDFNeedsNoExplanation() {
        XCTAssertNil(TypstPDFExporter.problem(with: output(), standard: .standard))
        XCTAssertNil(TypstPDFExporter.problem(with: output([diagnostic(.warning, "careful")]), standard: .pdfA2b),
                     "warnings do not stop an export")
    }

    func testADocumentWithErrorsSaysHowMany() {
        let one = TypstPDFExporter.problem(with: output(pdf: nil, [diagnostic(.error, "unknown variable: x")]), standard: .standard)
        XCTAssertEqual(one?.title, "Fix the errors first")
        XCTAssertTrue(one?.message.contains("has an error") == true)
        XCTAssertTrue(one?.message.contains("unknown variable: x") == true)
        let two = TypstPDFExporter.problem(with: output(pdf: nil, [diagnostic(.error, "first"), diagnostic(.error, "second"), diagnostic(.warning, "w")]),
                                           standard: .standard)
        XCTAssertTrue(two?.message.contains("2 errors") == true)
        XCTAssertTrue(two?.message.contains("first") == true)
        XCTAssertFalse(two?.message.contains("second") == true, "the first one is enough to start with")
    }

    func testADocumentThatCannotBeArchivalNamesTheStandard() {
        let problem = TypstPDFExporter.problem(with: output(pdf: nil, [diagnostic(.error, "PDF/A-2b error: missing document date")]), standard: .pdfA2b)
        XCTAssertEqual(problem?.title, "The document cannot be exported as PDF/A-2b")
        XCTAssertEqual(problem?.message, "PDF/A-2b error: missing document date")
        // The same message for a plain export is just an error of the document.
        XCTAssertEqual(TypstPDFExporter.problem(with: output(pdf: nil, [diagnostic(.error, "PDF/A-2b error: x")]), standard: .standard)?.title,
                       "Fix the errors first")
    }

    func testNothingAtAllIsStillSaidSomethingAbout() {
        XCTAssertEqual(TypstPDFExporter.problem(with: output(pdf: nil), standard: .standard)?.title, "Couldn’t export the PDF")
        XCTAssertEqual(TypstPDFExporter.problem(with: output(pdf: Data()), standard: .standard)?.title, "Couldn’t export the PDF")
    }
}

/// The ways an export can go.
@MainActor
final class TypstPDFExportFlowTests: XCTestCase {
    private let destination = URL(fileURLWithPath: "/somewhere/Thesis.pdf")

    private final class Log {
        var chose = 0
        var compiled: [TypstPDFStandard] = []
        var written: [(Data, URL)] = []
        var told: [(String, String)] = []
    }

    private func seams(_ log: Log, choice: TypstPDFExportFlow.Choice?, compile: @escaping (TypstPDFStandard) throws -> TypstCompileOutput,
                       write: @escaping (Data, URL) throws -> Void = { _, _ in }) -> TypstPDFExportFlow.Seams {
        TypstPDFExportFlow.Seams(
            choose: { log.chose += 1; return choice },
            compile: { standard in log.compiled.append(standard); return try compile(standard) },
            write: { data, url in log.written.append((data, url)); try write(data, url) },
            tell: { log.told.append(($0, $1)) })
    }

    func testCancellingThePanelDoesNothingMoreAndSaysNothing() async {
        let log = Log()
        let outcome = await TypstPDFExportFlow.run(seams(log, choice: nil) { _ in output() })
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(log.compiled.isEmpty)
        XCTAssertTrue(log.written.isEmpty)
        XCTAssertTrue(log.told.isEmpty)
    }

    func testAnExportCompilesAsTheChosenStandardThenWrites() async {
        let log = Log()
        let choice = TypstPDFExportFlow.Choice(url: destination, standard: .pdfA3b)
        let outcome = await TypstPDFExportFlow.run(seams(log, choice: choice) { _ in output(pages: 5) })
        XCTAssertEqual(outcome, .exported(url: destination, standard: .pdfA3b, pages: 5))
        XCTAssertEqual(log.compiled, [.pdfA3b])
        XCTAssertEqual(log.written.count, 1)
        XCTAssertEqual(log.written.first?.0, pdf)
        XCTAssertEqual(log.written.first?.1, destination)
        XCTAssertTrue(log.told.isEmpty)
    }

    func testADocumentWithErrorsWritesNothingAndIsSaidSo() async {
        let log = Log()
        let choice = TypstPDFExportFlow.Choice(url: destination, standard: .standard)
        let outcome = await TypstPDFExportFlow.run(seams(log, choice: choice) { _ in output(pdf: nil, [diagnostic(.error, "boom")]) })
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(log.written.isEmpty, "no file is touched")
        XCTAssertEqual(log.told.first?.0, "Fix the errors first")
    }

    func testADocumentThatCannotBeArchivalWritesNothingAndSaysWhy() async {
        let log = Log()
        let choice = TypstPDFExportFlow.Choice(url: destination, standard: .pdfA4)
        let outcome = await TypstPDFExportFlow.run(seams(log, choice: choice) { _ in
            output(pdf: nil, [diagnostic(.error, "PDF/A-4 error: something")])
        })
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(log.written.isEmpty)
        XCTAssertEqual(log.told.first?.0, "The document cannot be exported as PDF/A-4")
    }

    func testACompilerThatFailsIsReported() async {
        let log = Log()
        let choice = TypstPDFExportFlow.Choice(url: destination, standard: .standard)
        let outcome = await TypstPDFExportFlow.run(seams(log, choice: choice) { _ in throw TypstError.state("the document has not been compiled yet") })
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(log.written.isEmpty)
        XCTAssertEqual(log.told.first?.0, "Couldn’t export the PDF")
        XCTAssertTrue(log.told.first?.1.contains("not been compiled") == true)
    }

    func testAWriteThatFailsIsReportedByTheFilesName() async {
        let log = Log()
        let choice = TypstPDFExportFlow.Choice(url: destination, standard: .standard)
        let outcome = await TypstPDFExportFlow.run(seams(log, choice: choice, compile: { _ in output() },
                                                         write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }))
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(log.told.first?.0, "Couldn’t write “Thesis.pdf”")
    }

    func testThePanelIsAskedBeforeAnythingIsCompiled() async {
        let log = Log()
        _ = await TypstPDFExportFlow.run(seams(log, choice: nil) { _ in
            XCTFail("compiled before the reader chose")
            return output()
        })
        XCTAssertEqual(log.chose, 1)
    }
}

final class TypstPDFStandardTests: XCTestCase {
    func testEachStandardHasItsNameAndOnlyThePlainOneIsNotArchival() {
        XCTAssertEqual(TypstPDFStandard.allCases.map(\.title), ["PDF", "PDF/A-2b", "PDF/A-3b", "PDF/A-4"])
        XCTAssertEqual(TypstPDFStandard.allCases.map(\.isArchival), [false, true, true, true])
        XCTAssertEqual(TypstPDFStandard.allCases.map(\.rawValue), [0, 1, 2, 3], "the numbers the core knows them by")
    }
}
