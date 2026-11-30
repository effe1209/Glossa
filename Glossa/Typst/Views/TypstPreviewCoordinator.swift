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
    var readerDestination: PDFDestination? { get }
    func land(on destination: PDFDestination)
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
        state = .current
        if let pdfView { Self.replace(in: pdfView, with: fresh) }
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
        if let document, view.document !== document { view.document = document }
    }

    func detach(_ view: any TypstPreviewSurface) {
        if pdfView === view { pdfView = nil }
    }

    /// Swaps the document and puts the reader back where they were: the same page, clamped to the
    /// new page count, at the same point. A page that no longer exists lands on the top of the last
    /// one.
    private static func replace(in view: any TypstPreviewSurface, with new: PDFDocument) {
        guard view.document !== new else { return }
        var anchor: (index: Int, point: CGPoint)?
        if let destination = view.readerDestination, let page = destination.page, let old = view.document {
            let index = old.index(for: page)
            if index != NSNotFound { anchor = (index, destination.point) }
        }
        let isFirstDocument = view.document == nil
        view.document = new
        // The first document fits the pane's width; after that the reader's zoom is theirs.
        if isFirstDocument { view.autoScales = true }
        guard let anchor, let last = new.page(at: new.pageCount - 1) else { return }
        let index = min(anchor.index, new.pageCount - 1)
        guard let page = new.page(at: index) else { return }
        let point = index == anchor.index ? anchor.point : CGPoint(x: anchor.point.x, y: last.bounds(for: view.displayBox).maxY)
        view.land(on: PDFDestination(page: page, at: point))
    }
}

/// A decoded document crossing from the background task. PDFKit documents are not `Sendable`; this one
/// is made on one thread and only read on the main actor.
private nonisolated struct DecodedPDF: @unchecked Sendable {
    let document: PDFDocument?
    nonisolated init(_ document: PDFDocument?) { self.document = document }
}
