//
//  TypstPreviewCoordinator.swift
//  Glossa
//
//  Holds the preview of a Typst tab: the last valid PDF, what state it is in, and the one
//  `StablePDFView` showing it. A new result replaces the document where the reader was (page and
//  point), a failed compile keeps the last valid one and says it is outdated.
//
//  Owned by the tab's content, not by the view: the view can be torn down and rebuilt (a hidden
//  tab releasing memory) and the last valid preview is still here.
//

import AppKit
import Observation
import PDFKit

/// What the coordinator needs of the view showing the PDF. `StablePDFView` is the one conformer in the
/// app; the protocol keeps the coordinator free of the PDF view's dependencies.
@MainActor
protocol TypstPreviewSurface: AnyObject {
    var document: PDFDocument? { get set }
    var displayBox: PDFDisplayBox { get }
    var autoScales: Bool { get set }
    var scaleFactor: CGFloat { get set }
    var minScaleFactor: CGFloat { get set }
    var maxScaleFactor: CGFloat { get set }
    var readerDestination: PDFDestination? { get }
    func land(on destination: PDFDestination)
    /// Puts a picture of what is on screen over the view, so a document swap never shows the view's
    /// empty background while the new pages are drawn.
    func freezeFrame()
    /// Takes that picture away once the new pages are on screen.
    func thawFrame()
    /// How tall the view is in page units (its height over its scale).
    var visibleHeightInPageUnits: CGFloat { get }
    /// Marks a place for a moment: a ring that spreads and fades over `point` (page space) of `page`.
    func flash(on page: PDFPage, at point: CGPoint)
}

extension TypstPreviewSurface {
    func freezeFrame() {}
    func thawFrame() {}
    var visibleHeightInPageUnits: CGFloat { 0 }
    func flash(on page: PDFPage, at point: CGPoint) {}
}

/// Where the reader is in the preview.
struct TypstPreviewPosition: Equatable {
    /// 0-based page at the top of the view, and the point on it in page space.
    var page: Int
    var point: CGPoint
    var scale: CGFloat
    /// Whether the view was fitting the pane's width.
    var isAutoScaling: Bool
}

@MainActor
@Observable
final class TypstPreviewCoordinator {
    enum State: Equatable {
        /// Nothing has compiled yet.
        case empty
        /// The shown document is the newest result.
        case current
        /// The newest compile failed (`errorCount` errors; 0 when its PDF could not be read): the last
        /// valid document stays on show.
        case outdated(errorCount: Int)
        /// The newest compile failed and there is no valid document to show.
        case failedWithoutPreview(errorCount: Int)
    }

    /// The last valid document, or nil before the first one.
    private(set) var document: PDFDocument?
    /// The generation of `document`.
    private(set) var documentGeneration: Int?
    private(set) var state: State = .empty
    var pageCount: Int { document?.pageCount ?? 0 }

    /// The newest generation any result has carried; older results are dropped.
    @ObservationIgnored private var newestGeneration = Int.min
    @ObservationIgnored private weak var pdfView: (any TypstPreviewSurface)?
    /// Asks the source to show where a click came from: the page (from 1) and the point (points from the page's top-left).
    @ObservationIgnored var onSourceClick: ((_ page: Int, _ x: Double, _ y: Double) -> Void)?
    /// A place to go to when the first document is shown (a restored one).
    @ObservationIgnored private var pendingPosition: TypstPreviewPosition?
    /// The PDF the document was made from, kept while a hidden tab gives the document back.
    @ObservationIgnored private var retainedPDF: Data?
    /// The last place read from the view, kept for when there is no view to ask.
    @ObservationIgnored private var lastPosition: TypstPreviewPosition?
    /// The zoom the preview allows. PDFKit forgets the limits of a view when a document is assigned, so
    /// they are set again after every assignment.
    var scaleLimits: ClosedRange<CGFloat> = 0.1...8
    /// Counts zoom changes, so what reads the zoom state (the menus) is told when it moved.
    private(set) var zoomRevision = 0
    @ObservationIgnored private let scaleObserver = ObserverToken()

    // MARK: Results

    /// Shows the PDF of compile `generation`. The document is decoded off the main actor. A result
    /// older than one already received is ignored, as is one overtaken while it decoded.
    func show(pdf: Data, generation: Int) async {
        guard generation >= newestGeneration else { return }
        newestGeneration = generation
        let decoded = await Task.detached(priority: .userInitiated) { DecodedPDF(PDFDocument(data: pdf)) }.value
        guard generation == newestGeneration else { return }
        guard let fresh = decoded.document else {
            noteFailure(errorCount: 0)
            return
        }
        document = fresh
        documentGeneration = generation
        retainedPDF = pdf
        state = .current
        if let pdfView { replace(in: pdfView, with: fresh) }
    }

    /// Records that compile `generation` produced no PDF. The last valid document stays.
    func markFailed(errorCount: Int, generation: Int) {
        guard generation >= newestGeneration else { return }
        newestGeneration = generation
        noteFailure(errorCount: errorCount)
    }

    private func noteFailure(errorCount: Int) {
        state = document == nil ? .failedWithoutPreview(errorCount: errorCount) : .outdated(errorCount: errorCount)
    }

    // MARK: The view

    /// Starts showing in `view`: the last valid document at once, if there is one.
    func attach(_ view: any TypstPreviewSurface) {
        pdfView = view
        scaleObserver.set(NotificationCenter.default.addObserver(
            forName: .PDFViewScaleChanged, object: view, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.zoomRevision += 1 }
        })
        guard let document else {
            resumeAfterRelease()
            return
        }
        guard view.document !== document else { return }
        view.document = document
        applyScaleLimits(to: view)
        // The view has not been laid out yet: the place is applied once it has.
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view else { return }
            self.applyFirstDocumentSettings(to: view)
            self.applyPendingReveal()
        }
    }

    // MARK: Hidden tab

    /// Whether a view is showing the preview now.
    var hasView: Bool { pdfView != nil }

    /// Whether the document has been given back and is waiting to be made again.
    var isReleased: Bool { document == nil && retainedPDF != nil }

    /// A hidden tab gives back the decoded document and what the view holds of it. The PDF's bytes stay,
    /// and so does the reader's place, so the preview comes back where it was.
    func releaseDocument() {
        guard document != nil else { return }
        _ = capturePosition()
        pendingPosition = lastPosition
        pdfView?.document = nil
        document = nil
    }

    /// The tab is shown again: the document is made from the retained PDF.
    func resumeAfterRelease() {
        guard isReleased, let pdf = retainedPDF, let generation = documentGeneration else { return }
        Task { await show(pdf: pdf, generation: generation) }
    }

    // MARK: Position

    /// Where the reader is now, or the last place known when there is no view or document to ask.
    func capturePosition() -> TypstPreviewPosition? {
        if let pdfView, let document = pdfView.document,
           let destination = pdfView.readerDestination, let page = destination.page {
            let index = document.index(for: page)
            if index != NSNotFound {
                let position = TypstPreviewPosition(page: index, point: destination.point,
                                                    scale: pdfView.scaleFactor, isAutoScaling: pdfView.autoScales)
                lastPosition = position
                return position
            }
        }
        return pendingPosition ?? lastPosition
    }

    /// Puts the preview back where `position` says, once there is a document to show it in.
    func restore(_ position: TypstPreviewPosition) {
        lastPosition = position
        pendingPosition = position
        if let pdfView, pdfView.document != nil { applyFirstDocumentSettings(to: pdfView) }
    }

    /// The first document fits the pane's width; after that the reader's zoom is theirs. A restored
    /// position replaces the fit with the place and zoom it recorded.
    private func applyFirstDocumentSettings(to view: any TypstPreviewSurface) {
        guard let position = pendingPosition, let document = view.document, document.pageCount > 0 else {
            if pendingPosition == nil { view.autoScales = true }
            return
        }
        pendingPosition = nil
        if position.isAutoScaling {
            view.autoScales = true
        } else {
            view.autoScales = false
            view.scaleFactor = position.scale
        }
        let index = min(max(position.page, 0), document.pageCount - 1)
        guard let page = document.page(at: index) else { return }
        view.land(on: PDFDestination(page: page, at: position.point))
    }

    // MARK: Reveal (from the source)

    /// A place to show once there is a view and a document to show it in: set by `reveal` when there is not one yet (the
    /// preview was hidden when it was asked for).
    @ObservationIgnored private var pendingReveal: (page: Int, x: Double, y: Double)?

    /// Scrolls the preview so that the place (`page` from 1, then points from the page's top-left) is in the middle of the
    /// view, and marks it for a moment. With no view or no document yet the place is kept and shown as soon as they are
    /// there. Returns false for a page the document does not have.
    @discardableResult
    func reveal(page: Int, x: Double, y: Double) -> Bool {
        guard let view = pdfView, let document = view.document, document.pageCount > 0 else {
            pendingReveal = (page, x, y)
            return true
        }
        pendingReveal = nil
        guard page >= 1, page <= document.pageCount, let pdfPage = document.page(at: page - 1) else { return false }
        let bounds = pdfPage.bounds(for: .mediaBox)
        let landing = TypstPreviewReveal.landingPoint(typstY: y, pageBounds: bounds, visibleHeight: view.visibleHeightInPageUnits)
        view.land(on: PDFDestination(page: pdfPage, at: landing))
        let target = CGPoint(x: bounds.minX + CGFloat(x), y: bounds.maxY - CGFloat(y))
        // After the scroll has been laid out.
        DispatchQueue.main.async { [weak view] in view?.flash(on: pdfPage, at: target) }
        return true
    }

    /// Shows a place that was asked for before the view and document were there.
    private func applyPendingReveal() {
        guard let pending = pendingReveal else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingReveal != nil, self.pdfView?.document != nil else { return }
            self.reveal(page: pending.page, x: pending.x, y: pending.y)
        }
    }

    /// A double click or ⌘-click in the view on `page` at `point` (PDF space): the compiler is asked where it came from.
    func sourceClick(on page: PDFPage, at point: CGPoint) {
        guard let document = page.document else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        let typst = TypstSourceJump.typstPoint(forPDFPoint: point, pageBounds: page.bounds(for: .mediaBox))
        onSourceClick?(index + 1, typst.x, typst.y)
    }

    func detach(_ view: any TypstPreviewSurface) {
        if pdfView === view {
            pdfView = nil
            scaleObserver.set(nil)
        }
    }

    // MARK: Zoom

    private func applyScaleLimits(to view: any TypstPreviewSurface) {
        view.minScaleFactor = scaleLimits.lowerBound
        view.maxScaleFactor = scaleLimits.upperBound
    }

    /// How much one step of Zoom In or Out scales.
    static let zoomStep: CGFloat = 1.25

    private var zoomableView: (any TypstPreviewSurface)? {
        _ = zoomRevision
        guard let pdfView, pdfView.document != nil else { return nil }
        return pdfView
    }

    var canZoomIn: Bool { zoomableView.map { $0.scaleFactor < scaleLimits.upperBound - 0.001 } ?? false }
    var canZoomOut: Bool { zoomableView.map { $0.scaleFactor > scaleLimits.lowerBound + 0.001 } ?? false }
    /// Whether Actual Size would change anything: not already there, and not fitting the width.
    var canResetZoom: Bool { zoomableView.map { $0.autoScales || abs($0.scaleFactor - 1) > 0.001 } ?? false }
    var canFitWidth: Bool { zoomableView.map { !$0.autoScales } ?? false }

    /// What the zoom control shows: "Fit" while the width is fitted, else the scale in percent; nil with no document.
    var zoomLabel: String? {
        zoomableView.map { Self.zoomLabel(autoScales: $0.autoScales, scale: $0.scaleFactor) }
    }

    static func zoomLabel(autoScales: Bool, scale: CGFloat) -> String {
        autoScales ? "Fit" : "\(Int((scale * 100).rounded()))%"
    }

    func zoomIn() { zoom(by: Self.zoomStep) }
    func zoomOut() { zoom(by: 1 / Self.zoomStep) }

    func resetZoom() {
        guard let view = zoomableView else { return }
        view.autoScales = false
        view.scaleFactor = min(max(1, scaleLimits.lowerBound), scaleLimits.upperBound)
        zoomRevision += 1
    }

    func fitWidth() {
        guard let view = zoomableView else { return }
        view.autoScales = true
        zoomRevision += 1
    }

    private func zoom(by factor: CGFloat) {
        guard let view = zoomableView else { return }
        view.autoScales = false
        view.scaleFactor = min(max(view.scaleFactor * factor, scaleLimits.lowerBound), scaleLimits.upperBound)
        zoomRevision += 1
    }

    /// How long the previous frame stays over the view after a swap: PDFKit draws the new pages a few
    /// frames later, and until then the view shows its dark background.
    static let frameHold: Duration = .milliseconds(250)
    @ObservationIgnored private var thawTask: Task<Void, Never>?

    private func holdPreviousFrame(on view: any TypstPreviewSurface) {
        // Already holding one: the view underneath is the unfinished swap, the held picture is the good one.
        if thawTask == nil { view.freezeFrame() }
        thawTask?.cancel()
        thawTask = Task { [weak self, weak view] in
            try? await Task.sleep(for: Self.frameHold)
            guard !Task.isCancelled else { return }
            view?.thawFrame()
            self?.thawTask = nil
        }
    }

    /// Swaps the document and puts the reader back where they were: the same page, clamped to the
    /// new page count, at the same point. A page that no longer exists lands on the top of the last
    /// one.
    private func replace(in view: any TypstPreviewSurface, with new: PDFDocument) {
        guard view.document !== new else { return }
        var anchor: (index: Int, point: CGPoint)?
        if let destination = view.readerDestination, let page = destination.page, let old = view.document {
            let index = old.index(for: page)
            if index != NSNotFound {
                let current = (index: index, point: destination.point)
                // A shorter document moved the reader to its last page. If they have not moved since, the place they
                // meant is the one they had before, and a longer document gives it back; if they have moved, that
                // move is the place now.
                if let meant = intendedPlace, let landed = landedPlace, Self.isSamePlace(current, landed) {
                    anchor = meant
                } else {
                    anchor = current
                    intendedPlace = current
                }
            }
        }
        let isFirstDocument = view.document == nil
        if !isFirstDocument { holdPreviousFrame(on: view) }
        // Setting the scale limits switches off fitting the pane's width; a reader who was fitting keeps fitting.
        let wasFitting = view.autoScales
        view.document = new
        applyScaleLimits(to: view)
        if wasFitting { view.autoScales = true }
        if isFirstDocument {
            intendedPlace = nil
            landedPlace = nil
            applyFirstDocumentSettings(to: view)
            applyPendingReveal()
            return
        }
        guard let anchor, let last = new.page(at: new.pageCount - 1) else { return }
        let index = min(anchor.index, new.pageCount - 1)
        guard let page = new.page(at: index) else { return }
        let point = index == anchor.index ? anchor.point : CGPoint(x: anchor.point.x, y: last.bounds(for: view.displayBox).maxY)
        view.land(on: PDFDestination(page: page, at: point))
        // Where the view is now, to tell later whether the reader has moved it.
        if let destination = view.readerDestination, let landedOn = destination.page, view.document === new {
            let landedIndex = new.index(for: landedOn)
            if landedIndex != NSNotFound { landedPlace = (landedIndex, destination.point) }
        }
    }

    /// The place the reader had before a shorter document moved them, and where the view was just after the last landing.
    /// Without a move of the reader's own in between, the first is the place to go back to.
    @ObservationIgnored private var intendedPlace: (index: Int, point: CGPoint)?
    @ObservationIgnored private var landedPlace: (index: Int, point: CGPoint)?

    /// The same page, at the same height give or take what the view rounds.
    private static func isSamePlace(_ a: (index: Int, point: CGPoint), _ b: (index: Int, point: CGPoint)) -> Bool {
        a.index == b.index && abs(a.point.y - b.point.y) < 4
    }
}

/// A decoded document crossing from the background task. PDFKit documents are not `Sendable`; this one
/// is made on one thread and only read on the main actor.
private nonisolated struct DecodedPDF: @unchecked Sendable {
    let document: PDFDocument?
    nonisolated init(_ document: PDFDocument?) { self.document = document }
}

/// Holds one notification observer and removes it when replaced or released, from any thread.
private final class ObserverToken: @unchecked Sendable {
    private var token: NSObjectProtocol?
    func set(_ new: NSObjectProtocol?) {
        if let token { NotificationCenter.default.removeObserver(token) }
        token = new
    }
    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}
