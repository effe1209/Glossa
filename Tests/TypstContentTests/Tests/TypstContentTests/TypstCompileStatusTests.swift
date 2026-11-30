import PDFKit
import XCTest
@testable import TypstContent
@testable import TypstCore

private func pdf() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 100, height: 100)
    let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
    context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
    return data as Data
}

private func error(_ message: String = "boom") -> TypstDiagnostic {
    TypstDiagnostic(severity: .error, message: message, location: nil, hints: [], trace: [])
}

private func warning() -> TypstDiagnostic {
    TypstDiagnostic(severity: .warning, message: "careful", location: nil, hints: [], trace: [])
}

final class TypstCompileStatusTests: XCTestCase {
    private func make(compiling: Bool = false, _ preview: TypstPreviewCoordinator.State,
                      errors: Int = 0, warnings: Int = 0) -> TypstCompileStatus {
        .make(isCompiling: compiling, preview: preview, errorCount: errors, warningCount: warnings)
    }

    func testNothingCompiledYet() {
        XCTAssertEqual(make(.empty), .idle)
    }

    func testCompilingWinsOverEverything() {
        for preview: TypstPreviewCoordinator.State in [.empty, .current, .outdated(errorCount: 2), .failedWithoutPreview(errorCount: 1)] {
            XCTAssertEqual(make(compiling: true, preview, errors: 3), .compiling)
        }
    }

    func testACurrentPreviewWithNoProblemsIsUpToDate() {
        XCTAssertEqual(make(.current), .upToDate)
    }

    func testWarningsAreCounted() {
        XCTAssertEqual(make(.current, warnings: 2), .warnings(count: 2))
    }

    func testAFailedCompileCountsItsErrors() {
        XCTAssertEqual(make(.outdated(errorCount: 2), errors: 2), .failed(errorCount: 2))
        XCTAssertEqual(make(.failedWithoutPreview(errorCount: 1), errors: 1), .failed(errorCount: 1))
    }

    func testTheLargerOfTheTwoErrorCountsIsShown() {
        XCTAssertEqual(make(.outdated(errorCount: 0), errors: 3), .failed(errorCount: 3))
        XCTAssertEqual(make(.outdated(errorCount: 4), errors: 1), .failed(errorCount: 4))
    }

    func testAnUnreadableResultIsAFailureWithNoCount() {
        XCTAssertEqual(make(.outdated(errorCount: 0)), .failed(errorCount: 0))
    }

    func testErrorsInTheStoreFailTheStatusWhateverThePreviewSays() {
        XCTAssertEqual(make(.current, errors: 1), .failed(errorCount: 1))
        XCTAssertEqual(make(.empty, errors: 4), .failed(errorCount: 4))
    }

    func testTitles() {
        XCTAssertEqual(TypstCompileStatus.idle.title, "Not compiled")
        XCTAssertEqual(TypstCompileStatus.compiling.title, "Compiling…")
        XCTAssertEqual(TypstCompileStatus.upToDate.title, "Up to date")
        XCTAssertEqual(TypstCompileStatus.warnings(count: 1).title, "1 warning")
        XCTAssertEqual(TypstCompileStatus.warnings(count: 3).title, "3 warnings")
        XCTAssertEqual(TypstCompileStatus.failed(errorCount: 1).title, "1 error")
        XCTAssertEqual(TypstCompileStatus.failed(errorCount: 5).title, "5 errors")
        XCTAssertEqual(TypstCompileStatus.failed(errorCount: 0).title, "Failed")
    }

    func testEveryStatusHasADistinctSymbol() {
        let all: [TypstCompileStatus] = [.idle, .compiling, .upToDate, .warnings(count: 1), .failed(errorCount: 1)]
        XCTAssertEqual(Set(all.map(\.symbol)).count, all.count)
    }

    func testLayoutsAndWhatTheyShow() {
        XCTAssertEqual(TypstTabLayout.allCases, [.sourceOnly, .split, .previewOnly])
        XCTAssertEqual(TypstTabLayout.allCases.map(\.showsSource), [true, true, false])
        XCTAssertEqual(TypstTabLayout.allCases.map(\.showsPreview), [false, true, true])
        XCTAssertEqual(Set(TypstTabLayout.allCases.map(\.symbol)).count, 3)
        XCTAssertEqual(Set(TypstTabLayout.allCases.map(\.title)).count, 3)
    }
}

@MainActor
final class TypstContentCompileTests: XCTestCase {
    func testAFreshContentCanCompileAndSaysNotCompiledUntilItDoes() {
        let content = TypstContent()
        XCTAssertTrue(content.canCompile)
        XCTAssertEqual(content.status, .idle)
        XCTAssertFalse(content.compilation?.hasStarted ?? true)
    }

    func testCompileNowRunsTheHandler() {
        let content = TypstContent()
        var calls = 0
        content.compileHandler = { calls += 1 }
        XCTAssertTrue(content.canCompile)
        content.compileNow(); content.compileNow()
        XCTAssertEqual(calls, 2)
    }

    func testIsCompilingShowsInTheStatus() {
        let content = TypstContent()
        content.isCompiling = true
        XCTAssertEqual(content.status, .compiling)
        content.isCompiling = false
        XCTAssertEqual(content.status, .idle)
    }

    func testTheStatusFollowsThePreviewAndTheDiagnostics() async {
        let content = TypstContent()
        await content.preview.show(pdf: pdf(), generation: 1)
        XCTAssertEqual(content.status, .upToDate)
        content.diagnostics.update(diagnostics: [warning()], generation: 1)
        XCTAssertEqual(content.status, .warnings(count: 1))
        content.preview.markFailed(errorCount: 1, generation: 2)
        content.diagnostics.update(diagnostics: [error()], generation: 2)
        XCTAssertEqual(content.status, .failed(errorCount: 1))
    }
}
