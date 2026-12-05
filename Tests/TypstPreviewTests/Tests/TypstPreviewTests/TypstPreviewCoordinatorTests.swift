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

    // MARK: Previous frame stays up while a swap is drawn

    private func frozenOverlays(_ surface: Surface) -> Int {
        surface.host.subviews.filter { $0 !== surface.view && $0 is NSImageView }.count
    }

    func testTheFirstDocumentIsNotCovered() async {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        XCTAssertEqual(frozenOverlays(surface), 0)
    }

    func testASwapKeepsThePreviousFrameOverTheViewThenReleasesIt() async throws {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 2)
        XCTAssertEqual(frozenOverlays(surface), 1)
        try await Task.sleep(for: TypstPreviewCoordinator.frameHold + .milliseconds(300))
        XCTAssertEqual(frozenOverlays(surface), 0)
    }

    func testBackToBackSwapsKeepOneFrameAndReleaseItOnce() async throws {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        for generation in 2...5 {
            await coordinator.show(pdf: makePDF(pages: generation), generation: generation)
            XCTAssertEqual(frozenOverlays(surface), 1)
        }
        try await Task.sleep(for: TypstPreviewCoordinator.frameHold + .milliseconds(300))
        XCTAssertEqual(frozenOverlays(surface), 0)
        XCTAssertEqual(coordinator.pageCount, 5)
    }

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

    // MARK: A place that survives documents of any length (T5.3)

    /// The reader on `page` (0-based) at `y` (page space) of a `pages`-page document in `surface`.
    private func readerLands(on page: Int, y: CGFloat = 300, in surface: Surface) throws {
        surface.host.layoutSubtreeIfNeeded()
        let target = try XCTUnwrap(surface.view.document?.page(at: page))
        surface.view.land(on: PDFDestination(page: target, at: CGPoint(x: 0, y: y)))
    }

    func testAPlaceLostToAShortDocumentComesBackWhenTheDocumentGrowsAgain() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        try readerLands(on: 8, in: surface)
        let before = try XCTUnwrap(readerPosition(of: surface.view))

        await coordinator.show(pdf: makePDF(pages: 4), generation: 2)       // a deletion shortens it for a moment
        XCTAssertEqual(try XCTUnwrap(readerPosition(of: surface.view)).page, 3, "the last page, as before")
        await coordinator.show(pdf: makePDF(pages: 10), generation: 3)      // and the text is back
        let after = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(after.page, 8, "back where the reader was reading, not left on page 4")
        XCTAssertEqual(after.y, before.y, accuracy: 3)
    }

    func testAReaderWhoMovedWhileTheDocumentWasShortKeepsWhereTheyWent() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        try readerLands(on: 8, in: surface)
        await coordinator.show(pdf: makePDF(pages: 4), generation: 2)
        try readerLands(on: 1, y: 450, in: surface)                         // the reader scrolls up on their own
        await coordinator.show(pdf: makePDF(pages: 10), generation: 3)
        let after = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(after.page, 1, "the reader's own move wins over what they once had")
        XCTAssertEqual(after.y, 450, accuracy: 3)
    }

    func testAReaderWhoScrolledOnTheSamePageWhileTheDocumentWasShortKeepsThatToo() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        try readerLands(on: 8, in: surface)
        await coordinator.show(pdf: makePDF(pages: 4), generation: 2)       // on the last page, at its top
        try readerLands(on: 3, y: 380, in: surface)                          // 220 points down the same page
        await coordinator.show(pdf: makePDF(pages: 10), generation: 3)
        let after = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(after.page, 3, "where they scrolled to, not where they once were")
        XCTAssertEqual(after.y, 380, accuracy: 3)
    }

    func testAReaderWhoWentToAnotherPageAtTheSameHeightHasMoved() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        try readerLands(on: 8, y: 450, in: surface)
        await coordinator.show(pdf: makePDF(pages: 4), generation: 2)       // the last page, at its top (600)
        try readerLands(on: 1, y: 600, in: surface)                          // another page, the same height
        await coordinator.show(pdf: makePDF(pages: 10), generation: 3)
        XCTAssertEqual(try XCTUnwrap(readerPosition(of: surface.view)).page, 1)
    }

    func testTheOriginalPlaceIsKeptThroughSeveralShortDocuments() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 12), generation: 1)
        try readerLands(on: 9, in: surface)
        for (generation, pages) in [(2, 5), (3, 3), (4, 6), (5, 2), (6, 12)] {
            await coordinator.show(pdf: makePDF(pages: pages), generation: generation)
        }
        XCTAssertEqual(try XCTUnwrap(readerPosition(of: surface.view)).page, 9)
    }

    func testFiftyRecompilesWithAChangingNumberOfPagesNeverLoseThePlace() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        try readerLands(on: 6, in: surface)
        let before = try XCTUnwrap(readerPosition(of: surface.view))
        // 50 documents of 3 to 12 pages, in a fixed scramble.
        var pages = 7
        for generation in 2...51 {
            pages = 3 + (pages * 5 + generation) % 10
            await coordinator.show(pdf: makePDF(pages: pages), generation: generation)
            let now = try XCTUnwrap(readerPosition(of: surface.view))
            if pages > 6 {
                XCTAssertEqual(now.page, 6, "generation \(generation), \(pages) pages")
                XCTAssertEqual(now.y, before.y, accuracy: 3, "generation \(generation)")
            } else {
                XCTAssertEqual(now.page, pages - 1, "generation \(generation), \(pages) pages: the last page")
            }
        }
        await coordinator.show(pdf: makePDF(pages: 10), generation: 52)
        let end = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(end.page, 6)
        XCTAssertEqual(end.y, before.y, accuracy: 3)
    }

    func testTheZoomSurvivesDocumentsOfAnyLength() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 8), generation: 1)
        surface.view.scaleFactor = 1.5
        try readerLands(on: 5, in: surface)
        for (generation, pages) in [(2, 3), (3, 12), (4, 1), (5, 9)] {
            await coordinator.show(pdf: makePDF(pages: pages), generation: generation)
            XCTAssertEqual(surface.view.scaleFactor, 1.5, accuracy: 0.001, "\(pages) pages")
            XCTAssertFalse(surface.view.autoScales)
        }
    }

    func testAReaderFittingTheWidthKeepsFittingThroughDocumentsOfAnyLength() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 4), generation: 1)
        XCTAssertTrue(surface.view.autoScales)
        for (generation, pages) in [(2, 9), (3, 1), (4, 6)] {
            await coordinator.show(pdf: makePDF(pages: pages), generation: generation)
            XCTAssertTrue(surface.view.autoScales, "\(pages) pages")
        }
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

    // MARK: Remembering and restoring the place

    func testThePlaceCanBeReadBack() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        surface.host.layoutSubtreeIfNeeded()
        surface.view.autoScales = false
        surface.view.scaleFactor = 1.25
        let page = try XCTUnwrap(surface.view.document?.page(at: 4))
        surface.view.land(on: PDFDestination(page: page, at: CGPoint(x: 0, y: 300)))
        let position = try XCTUnwrap(coordinator.capturePosition())
        XCTAssertEqual(position.page, 4)
        XCTAssertEqual(position.point.y, 300, accuracy: 3)
        XCTAssertEqual(position.scale, 1.25, accuracy: 0.001)
        XCTAssertFalse(position.isAutoScaling)
    }

    func testThereIsNoPlaceBeforeAnything_IsShown() {
        XCTAssertNil(TypstPreviewCoordinator().capturePosition())
    }

    func testAPlaceRestoredBeforeTheFirstDocumentIsAppliedWhenItArrives() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        coordinator.restore(TypstPreviewPosition(page: 6, point: CGPoint(x: 0, y: 250), scale: 1.5, isAutoScaling: false))
        XCTAssertEqual(coordinator.capturePosition()?.page, 6, "until a view can tell, the restored place is the place")
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        surface.host.layoutSubtreeIfNeeded()
        XCTAssertFalse(surface.view.autoScales)
        XCTAssertEqual(surface.view.scaleFactor, 1.5, accuracy: 0.001)
        let after = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(after.page, 6)
        XCTAssertEqual(after.y, 250, accuracy: 3)
    }

    func testARestoredPageBeyondTheDocumentLandsOnItsLastPage() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        coordinator.restore(TypstPreviewPosition(page: 40, point: CGPoint(x: 0, y: 300), scale: 1, isAutoScaling: false))
        await coordinator.show(pdf: makePDF(pages: 4), generation: 1)
        surface.host.layoutSubtreeIfNeeded()
        XCTAssertEqual(try XCTUnwrap(readerPosition(of: surface.view)).page, 3)
    }

    func testARestoredFitToWidthKeepsFitting() async {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        coordinator.restore(TypstPreviewPosition(page: 1, point: CGPoint(x: 0, y: 300), scale: 0.4, isAutoScaling: true))
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        XCTAssertTrue(surface.view.autoScales)
    }

    func testARestoredPlaceIsAppliedOnlyOnce() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        coordinator.restore(TypstPreviewPosition(page: 5, point: CGPoint(x: 0, y: 300), scale: 1, isAutoScaling: false))
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        surface.host.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(surface.view.document?.page(at: 2))
        surface.view.land(on: PDFDestination(page: page, at: CGPoint(x: 0, y: 300)))   // the reader moved on
        await coordinator.show(pdf: makePDF(pages: 10), generation: 2)
        XCTAssertEqual(try XCTUnwrap(readerPosition(of: surface.view)).page, 2, "a later result keeps the reader's place")
    }

    func testWithoutAViewTheLastPlaceReadIsTheOneKnownNotTheRestoredOne() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        coordinator.restore(TypstPreviewPosition(page: 5, point: CGPoint(x: 0, y: 300), scale: 1, isAutoScaling: false))
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        surface.host.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(surface.view.document?.page(at: 2))
        surface.view.land(on: PDFDestination(page: page, at: CGPoint(x: 0, y: 300)))
        XCTAssertEqual(coordinator.capturePosition()?.page, 2)
        coordinator.detach(surface.view)
        XCTAssertEqual(coordinator.capturePosition()?.page, 2, "the restored place was used up")
    }

    func testAPlaceRestoredAfterTheDocumentIsShownIsAppliedAtOnce() async throws {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 10), generation: 1)
        surface.host.layoutSubtreeIfNeeded()
        coordinator.restore(TypstPreviewPosition(page: 7, point: CGPoint(x: 0, y: 300), scale: 1, isAutoScaling: false))
        XCTAssertEqual(try XCTUnwrap(readerPosition(of: surface.view)).page, 7)
    }

    // MARK: Zoom

    private func shown(pages: Int = 3) async -> (TypstPreviewCoordinator, Surface) {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: pages), generation: 1)
        return (coordinator, surface)
    }

    func testThereIsNothingToZoomWithoutADocument() {
        let coordinator = TypstPreviewCoordinator()
        let surface = Surface()
        coordinator.attach(surface.view)
        XCTAssertFalse(coordinator.canZoomIn)
        XCTAssertFalse(coordinator.canZoomOut)
        XCTAssertFalse(coordinator.canResetZoom)
        XCTAssertFalse(coordinator.canFitWidth)
        coordinator.zoomIn(); coordinator.zoomOut(); coordinator.resetZoom(); coordinator.fitWidth()
        XCTAssertEqual(surface.view.scaleFactor, 1, accuracy: 0.001)
    }

    func testZoomInAndOutStepTheScaleAndLeaveFitting() async {
        let (coordinator, surface) = await shown()
        surface.view.scaleFactor = 1
        coordinator.zoomIn()
        XCTAssertEqual(surface.view.scaleFactor, 1.25, accuracy: 0.001)
        XCTAssertFalse(surface.view.autoScales)
        coordinator.zoomOut(); coordinator.zoomOut()
        XCTAssertEqual(surface.view.scaleFactor, 0.8, accuracy: 0.001)
    }

    func testTheZoomLabelSaysFitOrThePercent() async {
        XCTAssertEqual(TypstPreviewCoordinator.zoomLabel(autoScales: true, scale: 1.7), "Fit")
        XCTAssertEqual(TypstPreviewCoordinator.zoomLabel(autoScales: false, scale: 1.25), "125%")
        XCTAssertEqual(TypstPreviewCoordinator.zoomLabel(autoScales: false, scale: 0.804), "80%")
        XCTAssertEqual(TypstPreviewCoordinator.zoomLabel(autoScales: false, scale: 0.809), "81%", "rounded, not cut")
        let (coordinator, surface) = await shown()
        surface.view.scaleFactor = 1
        coordinator.zoomIn()
        XCTAssertEqual(coordinator.zoomLabel, "125%")
        coordinator.fitWidth()
        XCTAssertEqual(coordinator.zoomLabel, "Fit")
        XCTAssertNil(TypstPreviewCoordinator().zoomLabel, "no document, no control")
        let bare = TypstPreviewCoordinator()
        let empty = Surface()
        bare.attach(empty.view)
        XCTAssertNil(bare.zoomLabel, "a view with no document yet shows no control either")
    }

    func testTheLimitsHoldAfterEveryDocument() async {
        let (coordinator, surface) = await shown()
        coordinator.scaleLimits = 0.5...3
        await coordinator.show(pdf: makePDF(pages: 2), generation: 2)
        XCTAssertEqual(surface.view.minScaleFactor, 0.5, accuracy: 0.001, "PDFKit resets them on a new document")
        XCTAssertEqual(surface.view.maxScaleFactor, 3, accuracy: 0.001)
    }

    func testZoomStopsAtTheLimits() async {
        let (coordinator, surface) = await shown()
        surface.view.autoScales = false
        surface.view.scaleFactor = 7
        XCTAssertTrue(coordinator.canZoomIn)
        coordinator.zoomIn()
        XCTAssertEqual(surface.view.scaleFactor, 8, accuracy: 0.001)
        XCTAssertFalse(coordinator.canZoomIn)
        XCTAssertTrue(coordinator.canZoomOut)
        surface.view.scaleFactor = 0.11
        coordinator.zoomOut()
        XCTAssertEqual(surface.view.scaleFactor, 0.1, accuracy: 0.001)
        XCTAssertFalse(coordinator.canZoomOut)
    }

    func testActualSizeGoesToOneHundredPercent() async {
        let (coordinator, surface) = await shown()
        surface.view.autoScales = false
        surface.view.scaleFactor = 2
        XCTAssertTrue(coordinator.canResetZoom)
        coordinator.resetZoom()
        XCTAssertEqual(surface.view.scaleFactor, 1, accuracy: 0.001)
        XCTAssertFalse(surface.view.autoScales)
        XCTAssertFalse(coordinator.canResetZoom, "already there")
    }

    func testFitWidthFitsAndIsOfferedOnlyWhenNotFitting() async {
        let (coordinator, surface) = await shown()
        surface.view.autoScales = false
        XCTAssertTrue(coordinator.canFitWidth)
        coordinator.fitWidth()
        XCTAssertTrue(surface.view.autoScales)
        XCTAssertFalse(coordinator.canFitWidth)
        XCTAssertTrue(coordinator.canResetZoom, "fitting is not 100%, so Actual Size is available")
    }

    func testTheZoomRevisionMovesWithEveryZoomAndWithPinch() async throws {
        let (coordinator, surface) = await shown()
        let start = coordinator.zoomRevision
        coordinator.zoomIn()
        XCTAssertGreaterThan(coordinator.zoomRevision, start)
        let afterButton = coordinator.zoomRevision
        NotificationCenter.default.post(name: .PDFViewScaleChanged, object: surface.view)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertGreaterThan(coordinator.zoomRevision, afterButton, "a pinch the view reports counts too")
    }

    func testADetachedViewsZoomIsNotWatched() async throws {
        let (coordinator, surface) = await shown()
        coordinator.detach(surface.view)
        let revision = coordinator.zoomRevision
        NotificationCenter.default.post(name: .PDFViewScaleChanged, object: surface.view)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(coordinator.zoomRevision, revision)
        XCTAssertFalse(coordinator.canZoomIn, "and there is no view to zoom")
    }

    // MARK: A hidden tab gives memory back

    func testReleasingDropsTheDocumentFromTheCoordinatorAndTheView() async {
        let (coordinator, surface) = await shown(pages: 5)
        XCTAssertFalse(coordinator.isReleased)
        coordinator.releaseDocument()
        XCTAssertNil(coordinator.document)
        XCTAssertNil(surface.view.document)
        XCTAssertTrue(coordinator.isReleased)
        XCTAssertEqual(coordinator.state, .current, "what the preview says about the last compile is unchanged")
        XCTAssertEqual(coordinator.documentGeneration, 1)
    }

    func testReleasingTwiceOrBeforeAnythingIsShownIsHarmless() async {
        let empty = TypstPreviewCoordinator()
        empty.releaseDocument()
        XCTAssertFalse(empty.isReleased)
        let (coordinator, _) = await shown()
        coordinator.releaseDocument()
        coordinator.releaseDocument()
        XCTAssertTrue(coordinator.isReleased)
    }

    func testResumingBringsTheDocumentBackWhereTheReaderWas() async throws {
        let (coordinator, surface) = await shown(pages: 10)
        surface.host.layoutSubtreeIfNeeded()
        surface.view.autoScales = false
        surface.view.scaleFactor = 1.5
        let page = try XCTUnwrap(surface.view.document?.page(at: 6))
        surface.view.land(on: PDFDestination(page: page, at: CGPoint(x: 0, y: 300)))
        coordinator.releaseDocument()

        coordinator.resumeAfterRelease()
        for _ in 0..<100 where surface.view.document == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        surface.host.layoutSubtreeIfNeeded()
        XCTAssertEqual(surface.view.document?.pageCount, 10)
        XCTAssertFalse(coordinator.isReleased)
        XCTAssertEqual(surface.view.scaleFactor, 1.5, accuracy: 0.001)
        let after = try XCTUnwrap(readerPosition(of: surface.view))
        XCTAssertEqual(after.page, 6)
        XCTAssertEqual(after.y, 300, accuracy: 3)
    }

    func testAViewBuiltWhileReleasedGetsTheDocumentBack() async throws {
        let (coordinator, first) = await shown(pages: 4)
        coordinator.detach(first.view)
        coordinator.releaseDocument()
        let rebuilt = Surface()
        coordinator.attach(rebuilt.view)
        for _ in 0..<100 where rebuilt.view.document == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(rebuilt.view.document?.pageCount, 4)
    }

    func testResumingWithNothingReleasedDoesNothing() async {
        let (coordinator, surface) = await shown()
        let document = surface.view.document
        coordinator.resumeAfterRelease()
        XCTAssertTrue(surface.view.document === document)
        let empty = TypstPreviewCoordinator()
        empty.resumeAfterRelease()
        XCTAssertNil(empty.document)
    }

    func testAResultThatArrivesWhileReleasedReplacesTheRetainedPDF() async throws {
        let (coordinator, surface) = await shown(pages: 3)
        coordinator.releaseDocument()
        await coordinator.show(pdf: makePDF(pages: 6), generation: 2)
        XCTAssertEqual(surface.view.document?.pageCount, 6)
        coordinator.releaseDocument()
        coordinator.resumeAfterRelease()
        for _ in 0..<100 where surface.view.document == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(surface.view.document?.pageCount, 6, "the newest PDF is the one retained")
    }

    func testThePlaceIsStillKnownWhileReleased() async throws {
        let (coordinator, surface) = await shown(pages: 10)
        surface.host.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(surface.view.document?.page(at: 4))
        surface.view.land(on: PDFDestination(page: page, at: CGPoint(x: 0, y: 300)))
        coordinator.releaseDocument()
        XCTAssertEqual(coordinator.capturePosition()?.page, 4, "so saving the tab's state while hidden keeps it")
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

    // MARK: Click to source (T5.1)

    func testAClickOnAPageIsReportedFromTheTopLeftOfThatPage() async throws {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        var reported: [(Int, Double, Double)] = []
        coordinator.onSourceClick = { reported.append(($0, $1, $2)) }
        let page = try XCTUnwrap(surface.view.document?.page(at: 1))
        coordinator.sourceClick(on: page, at: CGPoint(x: 50, y: 100))
        XCTAssertEqual(reported.count, 1)
        XCTAssertEqual(reported.first?.0, 2, "the second page, counted from 1")
        XCTAssertEqual(reported.first?.1, 50)
        XCTAssertEqual(reported.first?.2, 500, "page is 600 high: 100 up from the bottom is 500 down from the top")
    }

    func testAPageOutsideTheDocumentReportsNothing() async throws {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 1), generation: 1)
        var count = 0
        coordinator.onSourceClick = { _, _, _ in count += 1 }
        let stray = PDFPage()
        coordinator.sourceClick(on: stray, at: .zero)
        XCTAssertEqual(count, 0)
    }

    private func mouseDown(_ surface: Surface, at viewPoint: CGPoint, clickCount: Int, command: Bool = false) -> NSEvent {
        let windowPoint = surface.view.convert(viewPoint, to: nil)
        return NSEvent.mouseEvent(with: .leftMouseDown, location: windowPoint, modifierFlags: command ? .command : [],
                                  timestamp: 0, windowNumber: surface.window.windowNumber, context: nil,
                                  eventNumber: 0, clickCount: clickCount, pressure: 1)!
    }

    /// Only the clicks that are ours are sent through the view: any other goes to PDFKit, whose `mouseDown` runs its own
    /// tracking loop and waits for the button to come up, which a test cannot give it. That an ordinary click is not
    /// ours is `TypstSourceJump.isJumpGesture`'s rule, tested apart.
    func testDoubleClickAndCommandClickOnAPageAskForTheSource() async throws {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 1), generation: 1)
        surface.view.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(surface.view.document?.page(at: 0))
        let inside = surface.view.convert(CGPoint(x: 200, y: 300), from: page)
        var jumps: [(PDFPage, CGPoint)] = []
        surface.view.onSourceJump = { jumps.append(($0, $1)) }

        surface.view.mouseDown(with: mouseDown(surface, at: inside, clickCount: 2))
        XCTAssertEqual(jumps.count, 1)
        XCTAssertTrue(jumps.first?.0 === page)
        XCTAssertEqual(jumps.first?.1.x ?? 0, 200, accuracy: 2)
        XCTAssertEqual(jumps.first?.1.y ?? 0, 300, accuracy: 2, "the point on the page, in PDF space")
        surface.view.mouseDown(with: mouseDown(surface, at: inside, clickCount: 1, command: true))
        XCTAssertEqual(jumps.count, 2)
    }

    // MARK: Reveal from the source (T5.2)

    func testARevealPutsThePlaceInTheMiddleOfTheView() async throws {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        surface.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(coordinator.reveal(page: 3, x: 40, y: 100))
        try await Task.sleep(nanoseconds: 100_000_000)
        let page = try XCTUnwrap(surface.view.document?.page(at: 2))
        XCTAssertTrue(surface.view.visiblePages.contains { $0 === page })
        // The place is 40 points right and 100 down from the page's top-left: 500 up from its bottom in PDF space.
        let inView = surface.view.convert(CGPoint(x: 40, y: 500), from: page)
        XCTAssertEqual(inView.y, surface.view.bounds.midY, accuracy: surface.view.bounds.height * 0.25,
                       "near the middle of the view, not at its top edge")
    }

    func testARevealOfAPageTheDocumentDoesNotHaveIsRefused() async {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        XCTAssertFalse(coordinator.reveal(page: 3, x: 0, y: 0))
        XCTAssertFalse(coordinator.reveal(page: 0, x: 0, y: 0))
        XCTAssertFalse(coordinator.reveal(page: -1, x: 0, y: 0))
    }

    func testARevealAskedBeforeTheViewAndDocumentAreThereIsShownWhenTheyAre() async throws {
        let coordinator = TypstPreviewCoordinator()
        XCTAssertTrue(coordinator.reveal(page: 3, x: 40, y: 100), "kept, not lost")
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        surface.view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        let page = try XCTUnwrap(surface.view.document?.page(at: 2))
        XCTAssertTrue(surface.view.visiblePages.contains { $0 === page }, "the preview went to the place that was asked for")
    }

    func testARevealAskedWhenTheDocumentIsThereButNoViewIsShownWhenAViewArrives() async throws {
        let coordinator = TypstPreviewCoordinator()
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)   // no view yet: a hidden tab
        XCTAssertTrue(coordinator.reveal(page: 3, x: 40, y: 100))
        let surface = Surface()
        coordinator.attach(surface.view)
        surface.view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        let page = try XCTUnwrap(surface.view.document?.page(at: 2))
        XCTAssertTrue(surface.view.visiblePages.contains { $0 === page })
    }

    func testAShownRevealIsNotRepeatedWhenAViewIsRebuilt() async throws {
        let coordinator = TypstPreviewCoordinator()
        _ = coordinator.reveal(page: 3, x: 40, y: 100)
        let first = Surface()
        coordinator.attach(first.view)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        coordinator.detach(first.view)
        let second = Surface()
        coordinator.attach(second.view)
        second.view.layoutSubtreeIfNeeded()
        let top = try XCTUnwrap(second.view.document?.page(at: 0))
        second.view.land(on: PDFDestination(page: top, at: CGPoint(x: 0, y: 600)))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(second.view.visiblePages.contains { $0 === top }, "the reveal was used up")
    }

    func testARevealIsShownOnlyOnce() async throws {
        let coordinator = TypstPreviewCoordinator()
        _ = coordinator.reveal(page: 2, x: 0, y: 0)
        let surface = Surface()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 3), generation: 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        // The reader scrolls away; a later document does not pull the view back.
        let first = try XCTUnwrap(surface.view.document?.page(at: 0))
        surface.view.land(on: PDFDestination(page: first, at: CGPoint(x: 0, y: 600)))
        await coordinator.show(pdf: makePDF(pages: 3), generation: 2)
        try await Task.sleep(nanoseconds: 300_000_000)
        let firstOfNew = try XCTUnwrap(surface.view.document?.page(at: 0))
        XCTAssertTrue(surface.view.visiblePages.contains { $0 === firstOfNew }, "the reader's place, not the revealed one")
    }

    func testTheRingMarksThePlaceThenGoesAway() async throws {
        let surface = Surface()
        let coordinator = TypstPreviewCoordinator()
        coordinator.attach(surface.view)
        await coordinator.show(pdf: makePDF(pages: 2), generation: 1)
        surface.view.layoutSubtreeIfNeeded()
        func rings() -> Int { surface.host.subviews.filter { $0 is TypstRevealRing }.count }
        XCTAssertTrue(coordinator.reveal(page: 1, x: 100, y: 100))
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(rings(), 1)
        let ring = try XCTUnwrap(surface.host.subviews.first { $0 is TypstRevealRing })
        XCTAssertNil(ring.hitTest(CGPoint(x: ring.frame.midX, y: ring.frame.midY)), "it takes no clicks, even at its middle")
        // It is centred on the place: 100 points right of the page's left edge and 100 down from its top (500 up from the bottom).
        let page = try XCTUnwrap(surface.view.document?.page(at: 0))
        let expected = surface.host.convert(surface.view.convert(CGPoint(x: 100, y: 500), from: page), from: surface.view)
        XCTAssertEqual(ring.frame.midX, expected.x, accuracy: 3)
        XCTAssertEqual(ring.frame.midY, expected.y, accuracy: 3)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(rings(), 0)
    }
}
