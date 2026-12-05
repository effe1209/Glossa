//
//  TypstZoomControl.swift
//  Glossa
//
//  The zoom of the Typst preview, on the preview: zoom out, what the zoom is now (a click fits the width), zoom in.
//  The same steps as View ▸ Zoom In and Zoom Out, which it calls.
//

import SwiftUI

struct TypstZoomControl: View {
    let preview: TypstPreviewCoordinator

    var body: some View {
        if let label = preview.zoomLabel {
            HStack(spacing: 0) {
                Button { preview.zoomOut() } label: { Image(systemName: "minus").frame(width: 26, height: 24) }
                    .disabled(!preview.canZoomOut)
                    .help("Zoom Out")
                Button { preview.fitWidth() } label: {
                    Text(label).font(.system(size: 11, weight: .medium).monospacedDigit()).frame(minWidth: 44, minHeight: 24)
                }
                .disabled(!preview.canFitWidth)
                .help("Fit the page to the width")
                Button { preview.zoomIn() } label: { Image(systemName: "plus").frame(width: 26, height: 24) }
                    .disabled(!preview.canZoomIn)
                    .help("Zoom In")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
        }
    }
}
