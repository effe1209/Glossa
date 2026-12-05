//
//  TypstToolbar.swift
//  Glossa
//
//  The Typst tab's toolbar in the shared glass shell: how the last compilation went, Compile, and how
//  the tab divides its width between source and preview.
//

import SwiftUI

@MainActor
struct TypstToolbar: View {
    let content: TypstContent
    let layout: TypstTabLayout
    let onSelectLayout: (TypstTabLayout) -> Void

    @State private var showingInsert = false

    private var status: TypstCompileStatus { content.status }

    var body: some View {
        GlassToolbarShell {
            statusLabel
            GlassToolbarButton(icon: "play.fill", help: "Compile now", action: { content.compileNow() },
                               disabled: !content.canCompile || content.isCompiling, label: "Compile")
            GlassToolbarButton(icon: "plus.square", help: "Insert a table, image, heading and more", action: { showingInsert.toggle() },
                               disabled: !content.canInsertSnippet, label: "Insert")
                .popover(isPresented: $showingInsert, arrowEdge: .bottom) {
                    TypstInsertBar(content: content) { showingInsert = false }
                }
            GlassToolbarButton(icon: "square.and.arrow.up", help: "Export a PDF", action: { content.exportPDF() },
                               disabled: !content.canCompile || content.isExportingPDF, label: "Export PDF")
            Divider().frame(height: 16)
            ForEach(TypstTabLayout.allCases, id: \.self) { option in
                GlassToolbarButton(icon: option.symbol, help: option.title, action: { onSelectLayout(option) },
                                   label: option.title, isOn: layout == option, showsOnDot: layout == option)
            }
        }
    }

    private var statusLabel: some View {
        Label(status.title, systemImage: status.symbol)
            .labelStyle(.titleAndIcon)
            .font(.system(size: 12))
            .foregroundStyle(color(for: status))
            .padding(.horizontal, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Compilation: \(status.title)")
    }

    private func color(for status: TypstCompileStatus) -> Color {
        switch status {
        case .failed: .red
        case .warnings: .yellow
        case .upToDate: .green
        case .idle, .compiling, .downloading: .secondary
        }
    }
}
