import AppKit
import PDFKit
import XCTest
@testable import TypstPreview

/// A PDF of `pages` pages, each 400 × 600, carrying its page number as text.
private func makePDF(pages: Int) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 600)
    guard let consumer = CGDataConsumer(data: data as CFMutableData),
          let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
    for number in 0..<pages {
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: "Page \(number)", attributes: [.font: NSFont.systemFont(ofSize: 24)])
        let line = CTLineCreateWithAttributedString(text)
        context.textPosition = CGPoint(x: 40, y: 500)
        CTLineDraw(line, context)
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

@MainActor
private final class Surface {
    let window: NSWindow
    let host: PDFViewHost
    var view: StablePDFView { host.pdfView }

    init() {
        let pdfView = StablePDFView()
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.autoScales = false
        pdfView.scaleFactor = 1
        pdfView.showsDocumentActions = false
        host = PDFViewHost(pdfView: pdfView)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        host.layoutSubtreeIfNeeded()
    }
}

@MainActor
final class TypstPreviewCoordinatorTests: XCTestCase {

    // MARK: States and ordering

    func testItStartsEmpty() {
        let coordinator = TypstPreviewCoordinator()
        XCTAssertEqual(coordinator.state, .empty)
        XCTAssertNil(coordinator.document)
        XCTAssertEqual(coordinator.pageCount, 0)
    }

    func testAResultBecomesTheCurrentDocument() async {
        let coordinator = TypstPreviewCoordinator()
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        XCTAssertEqual(coordinator.state, .current)
        XCTAssertEqual(coordinator.pageCount, 3)
        XCTAssertEqual(coordinator.documentGeneration, 1)
    }

    func testAFailedCompileKeepsTheLastValidDocumentAndSaysItIsOutdated() async {
        let coordinator = TypstPreviewCoordinator()
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        let good = coordinator.document
        coordinator.markFailed(errorCount: 2, generation: 2)
        XCTAssertEqual(coordinator.state, .outdated(errorCount: 2))
        XCTAssertTrue(coordinator.document === good)
        XCTAssertEqual(coordinator.documentGeneration, 1)

        await coordinator.show(pdf: makePDF(pages: 4), generation: 3)
        XCTAssertEqual(coordinator.state, .current)
        XCTAssertEqual(coordinator.pageCount, 4)
    }

    func testAFailureBeforeAnyDocumentHasNothingToShow() {
        let coordinator = TypstPreviewCoordinator()
        coordinator.markFailed(errorCount: 1, generation: 1)
        XCTAssertEqual(coordinator.state, .failedWithoutPreview(errorCount: 1))
        XCTAssertNil(coordinator.document)
    }

    func testAnOlderResultIsIgnored() async {
        let coordinator = TypstPreviewCoordinator()
        await coordinator.show(pdf: makePDF(pages: 5), generation: 5)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 4)
        XCTAssertEqual(coordinator.pageCount, 5)
        XCTAssertEqual(coordinator.documentGeneration, 5)
        coordinator.markFailed(errorCount: 9, generation: 3)
        XCTAssertEqual(coordinator.state, .current)
    }

    func testAnOlderResultCannotUndoANewerFailure() async {
        let coordinator = TypstPreviewCoordinator()
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        coordinator.markFailed(errorCount: 1, generation: 3)
        await coordinator.show(pdf: makePDF(pages: 7), generation: 2)
        XCTAssertEqual(coordinator.state, .outdated(errorCount: 1))
        XCTAssertEqual(coordinator.pageCount, 2)
    }

    func testAResultOvertakenWhileItDecodesIsDropped() async {
        let coordinator = TypstPreviewCoordinator()
        let older = makePDF(pages: 2), newer = makePDF(pages: 6)
        async let first: Void = coordinator.show(pdf: older, generation: 1)
        async let second: Void = coordinator.show(pdf: newer, generation: 2)
        _ = await (first, second)
        XCTAssertEqual(coordinator.documentGeneration, 2)
        XCTAssertEqual(coordinator.pageCount, 6)
    }

    func testUnreadableDataKeepsTheLastValidDocument() async {
        let coordinator = TypstPreviewCoordinator()
        await coordinator.show(pdf: Data("not a pdf".utf8), generation: 1)
        XCTAssertEqual(coordinator.state, .failedWithoutPreview(errorCount: 0))
        await coordinator.show(pdf: makePDF(pages: 3), generation: 2)
        await coordinator.show(pdf: Data("not a pdf".utf8), generation: 3)
        XCTAssertEqual(coordinator.state, .outdated(errorCount: 0))
        XCTAssertEqual(coordinator.pageCount, 3)
        XCTAssertEqual(coordinator.documentGeneration, 2)
    }

    // MARK: The view

    func testAViewAttachedLaterGetsTheLastValidDocumentAtOnce() async {
        let coordinator = TypstPreviewCoordinator()
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        let surface = Surface()
        coordinator.attach(surface.view)
        XCTAssertTrue(surface.view.document === coordinator.document)
    }

    func testANewResultReachesTheAttachedView() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        XCTAssertNil(surface.view.document)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        XCTAssertTrue(surface.view.document === coordinator.document)
        await coordinator.show(pdf: makePDF(pages: 5), generation: 2)
        XCTAssertEqual(surface.view.document?.pageCount, 5)
    }

    func testAFailedCompileLeavesTheViewOnTheLastValidDocument() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        let shown = surface.view.document
        coordinator.markFailed(errorCount: 4, generation: 2)
        XCTAssertTrue(surface.view.document === shown)
    }

    func testADetachedViewIsLeftAlone() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        coordinator.detach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 5), generation: 2)
        XCTAssertEqual(surface.view.document?.pageCount, 3)
    }

    // MARK: Keeping the reader's place

    private func readerPosition(of view: StablePDFView) -> (page: Int, y: CGFloat)? {
        guard let destination = view.readerDestination, let page = destination.page,
              let document = view.document else { return nil }
        return (document.index(for: page), destination.point.y)
    }

    func testANewDocumentLandsWhereTheReaderWas() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        surface.host.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(surface.view.document?.page(at: 6))
        surface.view.land(on: PDFDestination(page: page, at: CGPoint(x: 0, y: 300)))
        let before = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(before.page, 6)

        await coordinator.show(pdf: makePDF(pages: 10), generation: 2)
        let after = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(after.page, 6)
        XCTAssertEqual(after.y, before.y, accuracy: 2)
    }

    func testAShorterDocumentLandsOnItsLastPage() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        surface.host.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(surface.view.document?.page(at: 8))
        surface.view.land(on: PDFDestination(page: page, at: CGPoint(x: 0, y: 300)))

        await coordinator.show(pdf: makePDF(pages: 4), generation: 2)
        let after = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(after.page, 3)
        XCTAssertEqual(after.y, 600, accuracy: 25, "the top of the last page, not its bottom")
    }

    func testTheFirstDocumentFitsTheWidthAndLaterOnesLeaveTheZoomAlone() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        XCTAssertFalse(surface.view.autoScales)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        XCTAssertTrue(surface.view.autoScales, "the first document fits the pane")
        surface.view.autoScales = false   // the reader zoomed
        await coordinator.show(pdf: makePDF(pages: 2), generation: 2)
        XCTAssertFalse(surface.view.autoScales, "a replacement does not take the zoom back")
    }

    func testTheZoomSurvivesAReplacement() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        surface.view.scaleFactor = 1.5
        await coordinator.show(pdf: makePDF(pages: 3), generation: 2)
        XCTAssertEqual(surface.view.scaleFactor, 1.5, accuracy: 0.001)
    }

    // MARK: Context menu

    private func menuTitles(_ surface: Surface) -> [String] {
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 100, y: 100), modifierFlags: [],
                                       timestamp: 0, windowNumber: surface.window.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: 1)!
        return surface.view.buildContextMenu(for: event, at: NSPoint(x: 100, y: 100)).items.map(\.title)
    }

    func testThePreviewMenuOffersNoBookmarkOrMarkdownCopy() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        let titles = menuTitles(surface)
        XCTAssertFalse(titles.contains("Bookmark Page"), "\(titles)")
        XCTAssertFalse(titles.contains("Copy Page as Markdown"), "\(titles)")
        XCTAssertFalse(titles.contains("Copy Document as Markdown"), "\(titles)")
    }

    func testAnOrdinaryPDFViewStillOffersThem() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        surface.view.showsDocumentActions = true
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        XCTAssertTrue(menuTitles(surface).contains("Bookmark Page"))
    }
}
