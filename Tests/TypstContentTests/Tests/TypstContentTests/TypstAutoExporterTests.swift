import Foundation
import XCTest
@testable import TypstContent
@testable import TypstCore

private let pdf = Data("%PDF-1.7\nauto\n%%EOF\n".utf8)

private func diagnostic(_ message: String) -> TypstDiagnostic {
    TypstDiagnostic(severity: .error, message: message, location: nil, hints: [], trace: [])
}

private func ok(pages: Int = 1) -> TypstCompileOutput {
    TypstCompileOutput(generation: 0, pdf: pdf, pageCount: pages, diagnostics: [], duration: .zero)
}

private func broken(_ message: String = "unknown variable: x") -> TypstCompileOutput {
    TypstCompileOutput(generation: 0, pdf: nil, pageCount: 0, diagnostics: [diagnostic(message)], duration: .zero)
}

/// T5.5: the rules of export on save.
@MainActor
final class TypstAutoExporterTests: XCTestCase {
    private let source = URL(fileURLWithPath: "/work/book/Thesis.typ")
    private let folder = URL(fileURLWithPath: "/work/book", isDirectory: true)

    private final class Log {
        var enabled = true
        var standard = TypstPDFStandard.standard
        var compiled: [TypstPDFStandard] = []
        var written: [URL] = []
        var asked: [URL] = []
        var events: [TypstAutoExporter.Event] = []
        var compileDelay: Duration = .zero
        var compileResult: () throws -> TypstCompileOutput = { ok() }
        var writeResult: (URL) throws -> Void = { _ in }
        var grant: URL?
        var compileStarts = 0
    }

    private func exporter(_ log: Log) -> TypstAutoExporter {
        TypstAutoExporter(TypstAutoExporter.Seams(
            policy: { (log.enabled, log.standard) },
            compile: { standard in
                log.compileStarts += 1
                if log.compileDelay > .zero { try? await Task.sleep(for: log.compileDelay) }
                log.compiled.append(standard)
                return try log.compileResult()
            },
            write: { _, url in log.written.append(url); try log.writeResult(url) },
            requestFolderAccess: { log.asked.append($0); return log.grant },
            notify: { log.events.append($0) }))
    }

    private func settle(_ milliseconds: Int = 200) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    // MARK: Where and when

    func testThePDFGoesBesideTheFileWithTheSameName() {
        XCTAssertEqual(TypstAutoExporter.destination(for: source), URL(fileURLWithPath: "/work/book/Thesis.pdf"))
        XCTAssertEqual(TypstAutoExporter.destination(for: URL(fileURLWithPath: "/a/my.notes.typ")).lastPathComponent, "my.notes.pdf")
        XCTAssertEqual(TypstAutoExporter.destination(for: URL(fileURLWithPath: "/a/Doc.TYP")).lastPathComponent, "Doc.pdf")
        XCTAssertEqual(TypstAutoExporter.destination(for: URL(fileURLWithPath: "/a/noext")).lastPathComponent, "noext.pdf")
    }

    func testWhenOffNothingHappens() async {
        let log = Log()
        log.enabled = false
        exporter(log).documentSaved(at: source)
        await settle()
        XCTAssertTrue(log.compiled.isEmpty)
        XCTAssertTrue(log.written.isEmpty)
        XCTAssertTrue(log.events.isEmpty)
    }

    func testASaveExportsWithTheChosenFormat() async {
        let log = Log()
        log.standard = .pdfA2b
        exporter(log).documentSaved(at: source)
        await settle()
        XCTAssertEqual(log.compiled, [.pdfA2b])
        XCTAssertEqual(log.written, [URL(fileURLWithPath: "/work/book/Thesis.pdf")])
        XCTAssertEqual(log.events, [.exported(URL(fileURLWithPath: "/work/book/Thesis.pdf"))])
    }

    func testTheSettingIsReadAtEverySave() async {
        let log = Log()
        let auto = exporter(log)
        auto.documentSaved(at: source)
        await settle()
        log.enabled = false
        auto.documentSaved(at: source)
        await settle()
        log.enabled = true
        log.standard = .pdfA4
        auto.documentSaved(at: source)
        await settle()
        XCTAssertEqual(log.compiled, [.standard, .pdfA4], "off in the middle: skipped; the format changed: used")
    }

    func testSwitchingItOffWhileItWaitsStopsTheExport() async {
        let log = Log()
        log.compileDelay = .milliseconds(150)
        let auto = exporter(log)
        auto.documentSaved(at: source)
        await settle(20)
        log.enabled = false
        auto.documentSaved(at: source)    // arrives while the first runs: nothing is queued while off
        await settle(400)
        XCTAssertEqual(log.compiled.count, 1)
    }

    func testAnExportQueuedBeforeItWasSwitchedOffDoesNotRun() async {
        let log = Log()
        log.compileDelay = .milliseconds(150)
        let auto = exporter(log)
        auto.documentSaved(at: source)
        await settle(20)
        auto.documentSaved(at: source)     // queued while on
        await settle(20)
        log.enabled = false                // switched off before the queued one gets its turn
        await settle(500)
        XCTAssertEqual(log.compileStarts, 1, "the follow-up was not made")
    }

    // MARK: Many saves

    func testSavesThatComeCloseTogetherAreOneExportAndOneMoreAtTheEnd() async {
        let log = Log()
        log.compileDelay = .milliseconds(120)
        let auto = exporter(log)
        for _ in 0..<6 { auto.documentSaved(at: source); await settle(10) }
        await settle(600)
        XCTAssertEqual(log.compileStarts, 2, "the running one, and a single one for everything that came meanwhile")
        XCTAssertEqual(log.written.count, 2)
    }

    func testTheLastSaveToAnotherPlaceWins() async {
        let log = Log()
        log.compileDelay = .milliseconds(100)
        let auto = exporter(log)
        auto.documentSaved(at: source)
        await settle(20)
        auto.documentSaved(at: URL(fileURLWithPath: "/work/book/Renamed.typ"))   // Save As while it ran
        await settle(500)
        XCTAssertEqual(log.written.last?.lastPathComponent, "Renamed.pdf")
    }

    // MARK: Failures

    func testADocumentWithErrorsLeavesThePDFAndSaysSoOnceNotAtEverySave() async {
        let log = Log()
        log.compileResult = { broken() }
        let auto = exporter(log)
        for _ in 0..<3 { auto.documentSaved(at: source); await settle(120) }
        XCTAssertTrue(log.written.isEmpty, "the PDF that is there is not touched")
        XCTAssertEqual(log.events, [.failed("Fix the errors first")], "said once")
    }

    func testAFailureIsSaidAgainAfterAnExportWorked() async {
        let log = Log()
        let auto = exporter(log)
        log.compileResult = { broken() }
        auto.documentSaved(at: source); await settle(120)
        log.compileResult = { ok() }
        auto.documentSaved(at: source); await settle(120)
        log.compileResult = { broken() }
        auto.documentSaved(at: source); await settle(120)
        XCTAssertEqual(log.events, [.failed("Fix the errors first"), .exported(TypstAutoExporter.destination(for: source)), .failed("Fix the errors first")])
    }

    func testADocumentThatCannotBeArchivalNamesTheStandard() async {
        let log = Log()
        log.standard = .pdfA3b
        log.compileResult = { broken("PDF/A-3b error: something") }
        exporter(log).documentSaved(at: source)
        await settle()
        XCTAssertEqual(log.events, [.failed("The document cannot be exported as PDF/A-3b")])
    }

    func testACompilerThatThrowsIsReported() async {
        let log = Log()
        log.compileResult = { throw TypstError.state("the document has not been compiled yet") }
        exporter(log).documentSaved(at: source)
        await settle()
        guard case .failed(let reason)? = log.events.first else { return XCTFail("\(log.events)") }
        XCTAssertTrue(reason.contains("not been compiled"), reason)
        XCTAssertTrue(log.written.isEmpty)
    }

    // MARK: The folder

    func testWhenTheFolderIsNotWritableTheReaderIsAskedOnceAndTheWriteIsTriedAgain() async {
        let log = Log()
        log.grant = folder
        var attempts = 0
        log.writeResult = { _ in attempts += 1; if attempts == 1 { throw CocoaError(.fileWriteNoPermission) } }
        exporter(log).documentSaved(at: source)
        await settle()
        XCTAssertEqual(log.asked, [folder])
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(log.events, [.exported(TypstAutoExporter.destination(for: source))])
    }

    func testARefusalIsNotAskedAgainThisSession() async {
        let log = Log()
        log.grant = nil
        log.writeResult = { _ in throw CocoaError(.fileWriteNoPermission) }
        let auto = exporter(log)
        for _ in 0..<3 { auto.documentSaved(at: source); await settle(120) }
        XCTAssertEqual(log.asked.count, 1, "asked once")
        XCTAssertEqual(log.events.count, 1, "and said once")
        guard case .failed(let reason)? = log.events.first else { return XCTFail() }
        XCTAssertTrue(reason.contains("no access"), reason)
    }

    func testAFolderThatIsNotTheDocumentsDoesNotCount() async {
        let log = Log()
        log.grant = URL(fileURLWithPath: "/elsewhere", isDirectory: true)
        log.writeResult = { _ in throw CocoaError(.fileWriteNoPermission) }
        exporter(log).documentSaved(at: source)
        await settle()
        XCTAssertEqual(log.written.count, 1, "no second try with a folder that does not hold the file")
        guard case .failed? = log.events.first else { return XCTFail() }
    }

    func testAWriteThatFailsEvenWithTheFolderIsReported() async {
        let log = Log()
        log.grant = folder
        log.writeResult = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        exporter(log).documentSaved(at: source)
        await settle()
        XCTAssertEqual(log.written.count, 2)
        guard case .failed(let reason)? = log.events.first else { return XCTFail() }
        XCTAssertTrue(reason.contains("Thesis.pdf"), reason)
    }

    func testACompilerThatFailsBecauseTheTabClosedSaysNothing() async {
        let log = Log()
        log.compileDelay = .milliseconds(100)
        log.compileResult = { throw TypstError.state("the compiler has stopped") }
        let auto = exporter(log)
        auto.documentSaved(at: source)
        await settle(20)
        auto.stop()
        await settle(300)
        XCTAssertTrue(log.events.isEmpty, "a tab that is gone gets no message")
    }

    // MARK: Going away

    func testAStoppedExporterSaysNothingAndWritesNothing() async {
        let log = Log()
        log.compileDelay = .milliseconds(100)
        let auto = exporter(log)
        auto.documentSaved(at: source)
        await settle(20)
        auto.stop()
        await settle(300)
        XCTAssertTrue(log.written.isEmpty)
        XCTAssertTrue(log.events.isEmpty)
        auto.documentSaved(at: source)
        await settle(100)
        XCTAssertEqual(log.compileStarts, 1, "and nothing starts again")
    }
}
