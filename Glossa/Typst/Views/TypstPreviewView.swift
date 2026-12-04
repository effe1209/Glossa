//
//  TypstPreviewView.swift
//  Glossa
//
//  The preview pane of a Typst tab: a `StablePDFView` in its `PDFViewHost`, read-only (no markup, no
//  bookmarks, no notes — the output is regenerated on every compile). What it shows and where it
//  stays is the coordinator's business.
//

import AppKit
import PDFKit
import SwiftUI

extension StablePDFView: TypstPreviewSurface {
    private static let frozenTag = NSUserInterfaceItemIdentifier("typst.frozenFrame")

    func freezeFrame() {
        guard let host = superview, frozenFrame == nil,
              let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        let overlay = NSImageView(frame: frame)
        overlay.identifier = Self.frozenTag
        overlay.image = image
        overlay.imageScaling = .scaleAxesIndependently
        overlay.autoresizingMask = [.width, .height]
        host.addSubview(overlay, positioned: .above, relativeTo: self)
    }

    func thawFrame() { frozenFrame?.removeFromSuperview() }

    private var frozenFrame: NSView? { superview?.subviews.first { $0.identifier == Self.frozenTag } }
}

/// Holds the PDF host and keeps it to its own frame. The host is opaque and paints its whole area; on its
/// own, beside the editor, it left the editor undrawn.
final class TypstPreviewContainer: NSView {
    let host: PDFViewHost

    init(host: PDFViewHost) {
        self.host = host
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        if host.frame != bounds { host.frame = bounds }
    }
}

struct TypstPreviewView: NSViewRepresentable {
    let coordinator: TypstPreviewCoordinator

    /// Lets the dismantle step hand the view back to the coordinator.
    final class Handle {
        let model: TypstPreviewCoordinator
        init(_ model: TypstPreviewCoordinator) { self.model = model }
    }

    func makeCoordinator() -> Handle { Handle(coordinator) }

    func makeNSView(context: Context) -> TypstPreviewContainer {
        let pdfView = StablePDFView()
        pdfView.wantsLayer = true
        pdfView.layer?.isOpaque = true
        pdfView.layer?.backgroundColor = DesignTokens.viewerBackground.cgColor
        pdfView.backgroundColor = DesignTokens.viewerBackground
        pdfView.displaysPageBreaks = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        coordinator.scaleLimits = DesignTokens.pdfMinScale...DesignTokens.pdfMaxScale
        // Fits the width until the reader zooms; the zoom controls come with the toolbar. Set after the
        // scale limits, which switch it off.
        pdfView.autoScales = true
        pdfView.interpolationQuality = .high
        pdfView.showsDocumentActions = false
        // Pinch and the PDF view's own zoom commands are the reader's to use.
        pdfView.onUserZoom = { _ in true }
        // A double click or ⌘-click shows where the text came from in the source.
        pdfView.onSourceJump = { [weak coordinator] page, point in coordinator?.sourceClick(on: page, at: point) }
        coordinator.attach(pdfView)
        return TypstPreviewContainer(host: PDFViewHost(pdfView: pdfView))
    }

    func updateNSView(_ container: TypstPreviewContainer, context: Context) {}

    static func dismantleNSView(_ container: TypstPreviewContainer, coordinator: Handle) {
        coordinator.model.detach(container.host.pdfView)
    }
}
