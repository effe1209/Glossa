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

    var visibleHeightInPageUnits: CGFloat { scaleFactor > 0 ? bounds.height / scaleFactor : 0 }

    /// A ring that spreads and fades over `point` of `page`, over the view, so the eye finds the place the source asked for.
    func flash(on page: PDFPage, at point: CGPoint) {
        guard let host = superview else { return }
        let center = host.convert(convert(point, from: page), from: self)
        let ring = TypstRevealRing(center: center)
        host.addSubview(ring, positioned: .above, relativeTo: self)
        ring.play()
    }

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
        /// Admits a pinch on the preview as the reader's own zoom (it then no longer fits the width).
        var pinchMonitor: Any?
        init(_ model: TypstPreviewCoordinator) { self.model = model }
        deinit { if let pinchMonitor { NSEvent.removeMonitor(pinchMonitor) } }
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
        context.coordinator.pinchMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak pdfView] event in
            if let pdfView, event.window === pdfView.window { _ = pdfView.beginUserMagnification(with: event) }
            return event
        }
        return TypstPreviewContainer(host: PDFViewHost(pdfView: pdfView))
    }

    func updateNSView(_ container: TypstPreviewContainer, context: Context) {}

    static func dismantleNSView(_ container: TypstPreviewContainer, coordinator: Handle) {
        if let monitor = coordinator.pinchMonitor { NSEvent.removeMonitor(monitor); coordinator.pinchMonitor = nil }
        coordinator.model.detach(container.host.pdfView)
    }
}

/// The ring `flash` draws: it takes no clicks, and removes itself when it has faded.
final class TypstRevealRing: NSView {
    private static let diameter: CGFloat = 34

    init(center: CGPoint) {
        super.init(frame: NSRect(x: center.x - Self.diameter, y: center.y - Self.diameter, width: Self.diameter * 2, height: Self.diameter * 2))
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var isFlipped: Bool { true }

    func play() {
        guard let layer else { return }
        let ring = CAShapeLayer()
        let size = Self.diameter
        ring.frame = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
        ring.path = CGPath(ellipseIn: CGRect(origin: .zero, size: ring.frame.size), transform: nil)
        ring.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        ring.strokeColor = NSColor.controlAccentColor.cgColor
        ring.lineWidth = 2
        layer.addSublayer(ring)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.duration = reduceMotion ? 0.9 : 0.8
        group.animations = [fade]
        if !reduceMotion {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.4
            grow.toValue = 1.5
            group.animations = [grow, fade]
        }
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards
        ring.add(group, forKey: "reveal")
        DispatchQueue.main.asyncAfter(deadline: .now() + group.duration + 0.05) { [weak self] in self?.removeFromSuperview() }
    }
}
