//
//  TypstTabView.swift
//  Glossa
//
//  A Typst tab: the source on the left, the preview on the right, a draggable divider between
//  them. The share the source takes is the tab's own (`TabUIState.typstSourceFraction`).
//

import AppKit
import SwiftUI

struct TypstTabView: View {
    let tabID: UUID
    let content: TypstContent
    let tabManager: TabManager

    init(tabID: UUID, content: TypstContent, tabManager: TabManager) {
        self.tabID = tabID
        self.content = content
        self.tabManager = tabManager
        // A file reopened where its cursor was starts with that place selected.
        let offset = content.buffer.cursorOffset
        _selection = State(initialValue: offset > 0 ? TypstSelectionRequest(range: offset..<offset, token: 1)
                                                    : TypstSelectionRequest(range: nil, token: 0))
    }

    /// Source font size until Typst has its own setting.
    private static let sourceFontSize: CGFloat = 14

    @State private var settingsManager = SettingsManager.shared
    @State private var selection: TypstSelectionRequest

    private var fraction: CGFloat { tabManager.typstSourceFraction(for: tabID) }

    /// Clearance for the floating tab bar and toolbar the tab sits beneath.
    private var topInset: CGFloat { TopChromeView.height(toolbarScale: settingsManager.toolbarScale) }

    var body: some View {
        VStack(spacing: 0) {
            panes
            TypstDiagnosticsBar(store: content.diagnostics) { item in
                guard let range = item.utf16Range else { return }
                selection = TypstSelectionRequest(range: range, token: selection.token + 1)
            }
        }
        .task { content.beginCompiling() }
    }

    private var layout: TypstTabLayout { tabManager.typstLayout(for: tabID) }

    private var panes: some View {
        GeometryReader { proxy in
            let total = proxy.size.width
            let sourceWidth: CGFloat = switch layout {
            case .sourceOnly: total
            case .split: (total * fraction).rounded()
            case .previewOnly: 0
            }
            ZStack(alignment: .leading) {
                Color(nsColor: .textBackgroundColor).ignoresSafeArea()
                HStack(spacing: 0) {
                    if layout.showsSource {
                        // Tied to the content, so a different document gets a fresh editor.
                        TypstSourceEditor(
                            buffer: content.buffer,
                            text: content.buffer.text,
                            fontSize: Self.sourceFontSize,
                            topInset: topInset,
                            appearanceName: nil,
                            reveal: SourceLineReveal(line: 0, token: 0),
                            selection: selection
                        )
                        .id(ObjectIdentifier(content))
                        .frame(width: sourceWidth)
                    }
                    if layout == .split { Divider() }
                    if layout.showsPreview {
                        TypstPreviewView(coordinator: content.preview)
                            .padding(.top, topInset)
                            .frame(maxWidth: .infinity)
                    }
                }
                if layout == .split {
                    SplitDividerHandle(
                        totalWidth: total,
                        fraction: fraction,
                        onChange: { tabManager.setTypstSourceFraction($0, for: tabID) },
                        onReset: { tabManager.setTypstSourceFraction(0.5, for: tabID) }
                    )
                    .frame(width: SplitDividerHandle.hitWidth)
                    .offset(x: sourceWidth - SplitDividerHandle.hitWidth / 2)
                    .padding(.top, topInset)
                }
            }
        }
    }
}
