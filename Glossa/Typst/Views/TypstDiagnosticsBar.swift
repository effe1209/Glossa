//
//  TypstDiagnosticsBar.swift
//  Glossa
//
//  The strip under a Typst tab that says how the last compilation went: the number of errors and
//  warnings, the diagnostic in focus, and arrows to step through them. Choosing one asks the editor
//  to select its range. Quick actions (locate a missing file, ...) come later.
//

import SwiftUI

/// What choosing and stepping do: move the store's selection, then ask the editor to show the
/// diagnostic. Apart from the view so it can be tested without one.
@MainActor
struct TypstDiagnosticNavigator {
    let store: TypstDiagnosticsStore
    /// Asked to select the diagnostic's range in the source.
    let onSelect: (TypstDiagnosticItem) -> Void

    func choose(_ item: TypstDiagnosticItem) {
        store.select(id: item.id)
        onSelect(item)
    }

    func step(_ direction: TypstDiagnosticsStore.Direction) {
        if let item = store.select(direction) { onSelect(item) }
    }
}

struct TypstDiagnosticsBar: View {
    let store: TypstDiagnosticsStore
    let onSelect: (TypstDiagnosticItem) -> Void
    /// The reader chose Locate… on a problem that a file can fix.
    var onLocate: (TypstDiagnosticItem) -> Void = { _ in }
    /// The reader chose Try Again on a problem that a package may fix (it was not downloaded).
    var onRetry: () -> Void = {}
    /// The reader chose Font Settings… on an unknown font.
    var onFontSettings: () -> Void = {}

    private var navigator: TypstDiagnosticNavigator { TypstDiagnosticNavigator(store: store, onSelect: onSelect) }

    var body: some View {
        if store.generation > 0 {
            HStack(spacing: 12) {
                counts
                if let item = store.selected ?? store.items.first {
                    Button { navigator.choose(item) } label: { message(of: item) }
                        .buttonStyle(.plain)
                        .help("Show in the source")
                    Spacer(minLength: 8)
                    if item.quickActions.contains(.locateFile), item.utf16Range != nil {
                        Button("Locate…") { onLocate(item) }
                            .buttonStyle(.borderless)
                            .help("Choose the file this path should lead to")
                    }
                    if item.quickActions.contains(.retry) {
                        Button("Try Again") { onRetry() }
                            .buttonStyle(.borderless)
                            .help("Compile again, fetching the package if downloads are allowed")
                    }
                    if item.quickActions.contains(.openFontSettings) {
                        Button("Font Settings…") { onFontSettings() }
                            .buttonStyle(.borderless)
                            .help("Add a folder of fonts, or see where documents can find them")
                    }
                    stepButton("chevron.left", label: "Previous Problem", direction: .previous)
                    stepButton("chevron.right", label: "Next Problem", direction: .next)
                } else {
                    Label("No problems", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .frame(maxWidth: .infinity)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Problems")
        }
    }

    private var counts: some View {
        HStack(spacing: 10) {
            Label("\(store.errorCount)", systemImage: "xmark.octagon.fill")
                .foregroundStyle(store.errorCount > 0 ? Color.red : Color.secondary)
                .accessibilityLabel(store.errorCount == 1 ? "1 error" : "\(store.errorCount) errors")
            Label("\(store.warningCount)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(store.warningCount > 0 ? Color.yellow : Color.secondary)
                .accessibilityLabel(store.warningCount == 1 ? "1 warning" : "\(store.warningCount) warnings")
        }
        .monospacedDigit()
    }

    private func message(of item: TypstDiagnosticItem) -> some View {
        HStack(spacing: 6) {
            if let line = item.line, let column = item.scalarColumn {
                Text("\(line):\(column)").foregroundStyle(.secondary).monospacedDigit()
            }
            Text(item.message).lineLimit(1).truncationMode(.tail)
        }
        .contentShape(Rectangle())
    }

    private func stepButton(_ symbol: String, label: String, direction: TypstDiagnosticsStore.Direction) -> some View {
        Button {
            navigator.step(direction)
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(.borderless)
        .disabled(store.items.isEmpty)
        .accessibilityLabel(label)
        .help(label)
    }
}
