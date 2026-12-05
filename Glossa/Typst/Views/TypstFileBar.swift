//
//  TypstFileBar.swift
//  Glossa
//
//  The strip above a project's source: one tab for each open file, in the order they were opened (the main file first,
//  starred, and never closed). A file with unsaved changes has a dot where the close button is; the button shows when
//  the pointer is over the tab. Tabs can be dragged to a new place (the main file stays first). The explorer's rows,
//  the diagnostics bar and the Go menu open and switch files in it too.
//

import AppKit
import SwiftUI

struct TypstFileBar: View {
    static let height: CGFloat = 28

    let files: TypstProjectFiles
    let onSelect: (String) -> Void
    let onClose: (String) -> Void
    let onMove: (String, Int) -> Void
    /// Splits the editor in two columns (or, when it is, goes back to one); nil for no button.
    var onToggleSplit: (() -> Void)?
    /// Shows a file in the second column.
    var onOpenToSide: ((String) -> Void)?

    @State private var hovered: String?

    var body: some View {
        let titles = TypstProjectFiles.tabTitles(for: files.order)
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(files.order.enumerated()), id: \.element) { index, path in
                            tab(path, title: titles[index], index: index)
                        }
                    }
                }
                .onChange(of: files.primary) { _, active in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(active) } }
            }
            if let onToggleSplit {
                Button(action: onToggleSplit) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 11))
                        .foregroundStyle(files.secondary == nil ? Color.secondary : Color.accentColor)
                        .frame(width: 30, height: Self.height)
                }
                .buttonStyle(.plain)
                .disabled(files.secondary == nil && files.order.count < 2)
                .help(files.secondary == nil ? "Split the editor in two columns" : "Back to one column")
                .accessibilityLabel(files.secondary == nil ? "Split Editor" : "Close Split")
            }
        }
        .font(.callout)
        .frame(height: Self.height)
        // Opaque, like the editor under it: the code that scrolls beneath must not show through the tabs.
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func tab(_ path: String, title: String, index: Int) -> some View {
        let isActive = path == files.primary
        let isDirty = files.buffer(for: path)?.isDirty == true
        let isMain = path == files.main
        return HStack(spacing: 6) {
            if isMain { Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(.yellow) }
            Text(title).lineLimit(1).foregroundStyle(isActive ? .primary : .secondary)
            ZStack {
                if !isMain, hovered == path || (isActive && !isDirty) {
                    Button { onClose(path) } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Close this file")
                    .accessibilityLabel("Close \(title)")
                } else if isDirty {
                    Circle().fill(.secondary).frame(width: 6, height: 6).accessibilityLabel("Unsaved changes")
                }
            }
            .frame(width: 12, height: 12)
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height)
        .background(isActive ? Color.primary.opacity(0.07) : Color.clear)
        .overlay(alignment: .bottom) {
            if isActive { Rectangle().fill(Color.accentColor).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture { onSelect(path) }
        .onHover { inside in
            if inside { hovered = path } else if hovered == path { hovered = nil }
        }
        .help(path)
        .id(path)
        .draggable(path)
        .dropDestination(for: String.self) { dropped, _ in
            guard let moved = dropped.first, moved != path else { return false }
            onMove(moved, index)
            return true
        }
        .contextMenu {
            if let onOpenToSide, files.order.count > 1 {
                Button("Open to the Side") { onOpenToSide(path) }
            }
            if !isMain { Button("Close") { onClose(path) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// The strip over the second column: the file in it, a menu to change it, and the button that goes back to one column.
struct TypstSecondaryFileBar: View {
    let files: TypstProjectFiles
    let onSelect: (String) -> Void
    let onClose: () -> Void

    var body: some View {
        let others = files.order.filter { $0 != files.primary }
        let titles = Dictionary(uniqueKeysWithValues: zip(files.order, TypstProjectFiles.tabTitles(for: files.order)))
        HStack(spacing: 6) {
            Menu {
                ForEach(others, id: \.self) { path in
                    Button { onSelect(path) } label: {
                        Label(path, systemImage: path == files.secondary ? "checkmark" : "doc.text")
                    }
                }
            } label: {
                Text(files.secondary.flatMap { titles[$0] } ?? "").lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("File in this column")
            if let secondary = files.secondary, files.buffer(for: secondary)?.isDirty == true {
                Circle().fill(.secondary).frame(width: 6, height: 6).accessibilityLabel("Unsaved changes")
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close this column")
            .accessibilityLabel("Close Split")
        }
        .font(.callout)
        .padding(.horizontal, DesignTokens.spacingSM)
        .frame(height: TypstFileBar.height)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }
}
