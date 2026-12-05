//
//  TypstExplorerView.swift
//  Glossa
//
//  The folder of a Typst project as a tree, in a column beside the source (not over it). Folders open as the reader
//  asks (`TypstFileTree` reads one folder at a time); the main file has a star; a file with errors or warnings has a
//  badge, and a closed folder shows the sum of what it holds. A click opens a text file into the source, and the file
//  being edited is marked.
//

import Observation
import SwiftUI
import TypstCore

/// The open folders and what each holds, for one project.
@MainActor
@Observable
final class TypstExplorerModel {
    let root: URL
    private(set) var expanded: Set<String> = []
    private var loaded: [String: [TypstFileNode]] = [:]

    init(root: URL) {
        self.root = root
        loaded[""] = TypstFileTree.children(of: "", in: root)
    }

    func children(of path: String) -> [TypstFileNode] { loaded[path] ?? [] }

    func isExpanded(_ path: String) -> Bool { expanded.contains(path) }

    func toggle(_ node: TypstFileNode) {
        guard node.isExpandable else { return }
        if expanded.remove(node.path) == nil {
            expanded.insert(node.path)
            loaded[node.path] = TypstFileTree.children(of: node.path, in: root)
        }
    }

    /// Reads the open folders again (files were added, renamed or removed). A folder that is gone closes.
    func reload() {
        loaded[""] = TypstFileTree.children(of: "", in: root)
        for path in expanded {
            let found = TypstFileTree.children(of: path, in: root)
            loaded[path] = found
            if found.isEmpty, !FileManager.default.fileExists(atPath: path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }.path) {
                expanded.remove(path)
                loaded[path] = nil
            }
        }
    }

    /// The rows to draw, in order, with how deep each is.
    var rows: [(node: TypstFileNode, depth: Int)] {
        var result: [(TypstFileNode, Int)] = []
        func add(_ path: String, depth: Int) {
            for node in children(of: path) {
                result.append((node, depth))
                if node.isExpandable, expanded.contains(node.path) { add(node.path, depth: depth + 1) }
            }
        }
        add("", depth: 0)
        return result
    }
}

struct TypstExplorerView: View {
    static let minimumWidth: CGFloat = 140
    static let maximumWidth: CGFloat = 420
    static let defaultWidth: CGFloat = 220

    let model: TypstExplorerModel
    let projectName: String
    /// The main file, from the root.
    let mainFile: String?
    /// The file being edited, from the root.
    var activeFile: String?
    /// Errors and warnings per file, from the last compilation.
    let badges: [String: TypstFileTree.Badge]
    let topInset: CGFloat
    /// The reader clicked a file that can be opened.
    var onOpen: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacingXS) {
            GlassSidebarTitle(text: projectName)
                .padding(.leading, DesignTokens.spacingMD)
                .padding(.trailing, DesignTokens.spacingSM)
                .padding(.top, topInset + DesignTokens.spacingSM)
            GlassSidebarList {
                let rows = model.rows
                if rows.isEmpty {
                    GlassSidebarEmptyState(text: "This folder is empty")
                }
                ForEach(rows, id: \.node.id) { row in
                    TypstExplorerRow(node: row.node, depth: row.depth, isExpanded: model.isExpanded(row.node.path),
                                     isMain: row.node.path == mainFile, isActive: row.node.path == activeFile,
                                     badge: badges[row.node.path], imageURL: row.node.isViewableImage ? model.root.appendingPathComponent(row.node.path) : nil) {
                        if row.node.isExpandable { model.toggle(row.node) } else if row.node.isEditable { onOpen(row.node.path) }
                    }
                }
            }
        }
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project files")
    }
}

private struct TypstExplorerRow: View {
    let node: TypstFileNode
    let depth: Int
    let isExpanded: Bool
    let isMain: Bool
    var isActive = false
    let badge: TypstFileTree.Badge?
    /// Where the picture is, for a picture the row can show.
    var imageURL: URL?
    let toggle: () -> Void

    @State private var showsImage = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: node.isExpandable ? (isExpanded ? "chevron.down" : "chevron.right") : "")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 10)
            Image(systemName: Self.symbol(for: node))
                .foregroundStyle(node.link == .outside || node.link == .broken ? .tertiary : .secondary)
                .frame(width: 16)
            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(node.link == .outside || node.link == .broken ? .secondary : .primary)
            if isMain {
                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow)
                    .accessibilityLabel("Main file")
            }
            Spacer(minLength: 2)
            if let badge, !badge.isEmpty {
                Text(badge.errors > 0 ? "\(badge.errors)" : "\(badge.warnings)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .background(Capsule().fill(badge.errors > 0 ? Color.red : Color.orange))
                    .accessibilityLabel(badge.errors > 0 ? "\(badge.errors) errors" : "\(badge.warnings) warnings")
            }
        }
        .font(.callout)
        .padding(.leading, CGFloat(depth) * 12)
        .padding(.vertical, 3)
        .background(isActive ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { if imageURL != nil { showsImage.toggle() } else { toggle() } }
        .popover(isPresented: $showsImage, arrowEdge: .trailing) {
            if let imageURL { TypstImagePreview(url: imageURL, name: node.name) }
        }
        .help(Self.tooltip(for: node))
    }

    static func symbol(for node: TypstFileNode) -> String {
        if node.link == .broken { return "questionmark.square.dashed" }
        switch node.kind {
        case .folder: return "folder"
        case .typst: return "doc.text"
        case .image: return "photo"
        case .bibliography: return "books.vertical"
        case .data: return "tablecells"
        case .font: return "textformat"
        case .pdf: return "doc.richtext"
        case .text: return "doc.plaintext"
        case .other: return "doc"
        }
    }

    static func tooltip(for node: TypstFileNode) -> String {
        switch node.link {
        case .outside: return "\(node.name) is a link to something outside the project; Typst cannot read it."
        case .broken: return "\(node.name) is a link to something that is not there."
        default: return node.path
        }
    }
}

extension TypstExplorerView {
    /// The badges of the last compilation by file, with each folder holding the sum of what is inside it.
    @MainActor
    static func badges(from store: TypstDiagnosticsStore) -> [String: TypstFileTree.Badge] {
        var perFile: [String: TypstFileTree.Badge] = [:]
        for (file, items) in store.byFile {
            var badge = TypstFileTree.Badge()
            for item in items {
                if item.severity == .error { badge.errors += 1 } else { badge.warnings += 1 }
            }
            perFile[file] = badge
        }
        return TypstFileTree.badges(files: perFile)
    }
}

/// A picture of the project, shown beside its row in the explorer.
private struct TypstImagePreview: View {
    let url: URL
    let name: String

    var body: some View {
        VStack(spacing: 8) {
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 360, maxHeight: 360)
                Text("\(name) · \(Int(image.size.width)) × \(Int(image.size.height))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("“\(name)” can’t be shown.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(minWidth: 160)
    }
}
