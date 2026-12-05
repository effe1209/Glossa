//
//  TypstFileBar.swift
//  Glossa
//
//  The strip above a project's source: the file being edited, with a popup of the files open (not tabs) and a button that
//  closes the file when it is not the main one. A file with unsaved changes has a dot. The explorer's rows and the
//  diagnostics bar open files into it too.
//

import AppKit
import SwiftUI

struct TypstFileBar: View {
    static let height: CGFloat = 28

    let files: TypstProjectFiles
    let onSelect: (String) -> Void
    let onClose: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(files.order, id: \.self) { path in
                    Button {
                        onSelect(path)
                    } label: {
                        let isDirty = files.buffer(for: path)?.isDirty == true
                        Label(path + (path == files.main ? "  ★" : "") + (isDirty ? "  •" : ""),
                              systemImage: path == files.active ? "checkmark" : "doc.text")
                    }
                }
            } label: {
                Text(files.active)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Open files")
            // Beside the menu, not in its label: a menu's label is not redrawn as the text changes.
            if files.buffer(for: files.active)?.isDirty == true {
                Circle().fill(.secondary).frame(width: 6, height: 6).accessibilityLabel("Unsaved changes")
            }
            Spacer(minLength: 0)
            if files.active != files.main {
                Button {
                    onClose(files.active)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close this file")
                .accessibilityLabel("Close File")
            }
        }
        .font(.callout)
        .padding(.horizontal, DesignTokens.spacingSM)
        .frame(height: Self.height)
        // Opaque, like the editor under it: the code that scrolls beneath must not show through the file name.
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }
}
