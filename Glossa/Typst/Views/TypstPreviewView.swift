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

extension StablePDFView: TypstPreviewSurface {}

struct TypstPreviewView: NSViewRepresentable {
    let coordinator: TypstPreviewCoordinator

    /// Lets the dismantle step hand the view back to the coordinator.
    final class Handle {
        let model: TypstPreviewCoordinator
        init(_ model: TypstPreviewCoordinator) { self.model = model }
    }

    func makeCoordinator() -> Handle { Handle(coordinator) }

    func makeNSView(context: Context) -> PDFViewHost {
        let pdfView = StablePDFView()
        pdfView.wantsLayer = true
        pdfView.layer?.isOpaque = true
        pdfView.layer?.backgroundColor = DesignTokens.viewerBackground.cgColor
        pdfView.backgroundColor = DesignTokens.viewerBackground
        pdfView.displaysPageBreaks = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        // Fits the width until the reader zooms; the zoom controls come with the toolbar.
        pdfView.autoScales = true
        pdfView.minScaleFactor = DesignTokens.pdfMinScale
        pdfView.maxScaleFactor = DesignTokens.pdfMaxScale
        pdfView.interpolationQuality = .high
        pdfView.showsDocumentActions = false
        coordinator.attach(pdfView)
        return PDFViewHost(pdfView: pdfView)
    }

    func updateNSView(_ host: PDFViewHost, context: Context) {}

    static func dismantleNSView(_ host: PDFViewHost, coordinator: Handle) {
        coordinator.model.detach(host.pdfView)
    }
}
