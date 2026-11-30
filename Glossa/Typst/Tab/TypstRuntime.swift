//
//  TypstRuntime.swift
//  Glossa
//
//  The view-layer projection of a Typst tab: the stable tab id plus the live
//  `TypstContent` the editor and preview will bind to. Peer of `MarkdownRuntime`
//  and `EPUBRuntime`. It answers the menu commands a Typst tab supports: zoom of the preview, Go to Line.
//  Find and Replace are the content's `TypstFindDriver`, behind the shared Find bar.
//

import Foundation
import MarkdownEngine

struct TypstRuntime: Identifiable {
    let tabID: UUID
    let content: TypstContent
    var id: UUID { tabID }
}

/// What the menus ask of a Typst tab. The preview zooms; Back and Forward, pages and comments are not
/// Typst's.
extension TypstRuntime: ContentCommands {
    var findDriver: (any FindDriving)? { content.find }
    var acceptsViewCommands: Bool { true }

    var goToDialogTitle: String { "Go to Line…" }
    var canShowGoToDialog: Bool { true }

    var canGoBack: Bool { false }
    var canGoForward: Bool { false }
    func goBack() {}
    func goForward() {}

    var canZoomIn: Bool { content.preview.canZoomIn }
    var canZoomOut: Bool { content.preview.canZoomOut }
    var canResetZoom: Bool { content.preview.canResetZoom }
    func zoomIn() { content.preview.zoomIn() }
    func zoomOut() { content.preview.zoomOut() }
    func resetZoom() { content.preview.resetZoom() }

    var zoomToFitTitle: String { "Fit Width" }
    var canZoomToFit: Bool { content.preview.canFitWidth }
    func zoomToFit() { content.preview.fitWidth() }

    func followLinkFragment(_ fragment: String, at url: URL) async -> Bool { false }
}
