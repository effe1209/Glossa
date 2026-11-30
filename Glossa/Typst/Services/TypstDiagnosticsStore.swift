//
//  TypstDiagnosticsStore.swift
//  Glossa
//
//  The diagnostics of the latest compilation, ready for an editor and a list: grouped by file, with
//  ranges in the editor's UTF-16 units and 1-based lines and columns, counted, classified, and with a
//  selection that steps through them. The core reports UTF-8 byte offsets; the conversion happens
//  here, with `TextOffsets`, from the text the caller supplies for each file.
//
//  The text must be the one that was compiled. If the user has typed since, ranges are as stale as
//  the result is, and the next result replaces them; a result older than the one shown is ignored.
//

import Foundation
import TypstCore
import Observation

/// One diagnostic, normalized.
nonisolated struct TypstDiagnosticItem: Identifiable, Equatable, Sendable {
    /// Position in `TypstDiagnosticsStore.items` for its generation.
    let id: Int
    let diagnostic: TypstDiagnostic
    let kind: TypstDiagnosticKind
    /// The project file it points into; nil for a problem with no place or inside a package.
    let file: String?
    /// The range in that file's text in UTF-16 units (an `NSRange`'s), clamped to it. Nil when the
    /// file's text was not available.
    let utf16Range: Range<Int>?
    /// Where it starts, 1-based. Nil as for `utf16Range`.
    let line: Int?
    let utf16Column: Int?
    /// 1-based, in Unicode scalars: what the Typst command line prints.
    let scalarColumn: Int?

    var severity: TypstDiagnostic.Severity { diagnostic.severity }
    var message: String { diagnostic.message }
    var quickActions: [TypstQuickAction] { kind.quickActions }
}

@MainActor
@Observable
final class TypstDiagnosticsStore {
    enum Direction: Sendable { case next, previous }

    /// The generation the items come from (0 before any result).
    private(set) var generation: UInt64 = 0
    /// Errors first, then warnings; inside each, project files by path and position, then the rest
    /// in the order the core gave them. This is the order `select` steps through.
    private(set) var items: [TypstDiagnosticItem] = []
    /// The items that point into a project file, per file, by position.
    private(set) var byFile: [String: [TypstDiagnosticItem]] = [:]
    private(set) var errorCount = 0
    private(set) var warningCount = 0
    private(set) var selectedID: Int?

    var selected: TypstDiagnosticItem? {
        selectedID.flatMap { id in items.indices.contains(id) ? items[id] : nil }
    }

    /// Returns the text of a project file as it was compiled, or nil if it has none.
    private let textProvider: @MainActor (String) -> String?

    init(textProvider: @escaping @MainActor (String) -> String?) {
        self.textProvider = textProvider
    }

    // MARK: Updating

    /// Shows the diagnostics of a finished compilation. Ignored if an older generation than the one
    /// shown. A selected diagnostic stays selected if the new result still has it.
    func update(with output: TypstCompileOutput) {
        update(diagnostics: output.diagnostics, generation: output.generation)
    }

    func update(diagnostics: [TypstDiagnostic], generation: UInt64) {
        guard generation >= self.generation else { return }
        let previous = selected?.diagnostic
        self.generation = generation

        var offsetsByFile: [String: TextOffsets?] = [:]
        func offsets(for file: String) -> TextOffsets? {
            if let known = offsetsByFile[file] { return known }
            let made = textProvider(file).map(TextOffsets.init)
            offsetsByFile[file] = .some(made)
            return made
        }

        struct Draft {
            let diagnostic: TypstDiagnostic
            let file: String?
            let range: Range<Int>?
            let lineColumn: LineColumn?
            let original: Int
        }
        var drafts: [Draft] = []
        for (original, diagnostic) in diagnostics.enumerated() {
            var file: String?
            var range: Range<Int>?
            var lineColumn: LineColumn?
            if let location = diagnostic.location, location.isInProject {
                file = location.file
                if let table = offsets(for: location.file) {
                    range = location.utf16Range(in: table)
                    lineColumn = location.lineColumn(in: table)
                }
            }
            drafts.append(Draft(diagnostic: diagnostic, file: file, range: range, lineColumn: lineColumn, original: original))
        }

        func rank(_ severity: TypstDiagnostic.Severity) -> Int { severity == .error ? 0 : 1 }
        drafts.sort { a, b in
            let (ra, rb) = (rank(a.diagnostic.severity), rank(b.diagnostic.severity))
            if ra != rb { return ra < rb }
            switch (a.file, b.file) {
            case let (fa?, fb?):
                if fa != fb { return fa < fb }
                let (sa, sb) = (a.diagnostic.location?.start ?? 0, b.diagnostic.location?.start ?? 0)
                if sa != sb { return sa < sb }
                return a.original < b.original
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.original < b.original
            }
        }

        items = drafts.enumerated().map { index, draft in
            TypstDiagnosticItem(
                id: index,
                diagnostic: draft.diagnostic,
                kind: draft.diagnostic.kind,
                file: draft.file,
                utf16Range: draft.range,
                line: draft.lineColumn?.line,
                utf16Column: draft.lineColumn?.utf16Column,
                scalarColumn: draft.lineColumn?.scalarColumn
            )
        }
        byFile = Dictionary(grouping: items.filter { $0.file != nil }, by: { $0.file! })
        errorCount = items.filter { $0.severity == .error }.count
        warningCount = items.count - errorCount
        selectedID = previous.flatMap { kept in items.first { $0.diagnostic == kept }?.id }
    }

    /// Forgets everything, for a project that was closed or reset. The next result is accepted
    /// whatever its generation.
    func clear() {
        generation = 0
        items = []
        byFile = [:]
        errorCount = 0
        warningCount = 0
        selectedID = nil
    }

    // MARK: Selecting

    /// Moves the selection to the next or previous diagnostic, wrapping around; with none selected,
    /// next picks the first and previous the last. Returns the new selection, nil if there are none.
    @discardableResult
    func select(_ direction: Direction) -> TypstDiagnosticItem? {
        guard !items.isEmpty else {
            selectedID = nil
            return nil
        }
        switch (direction, selectedID) {
        case (.next, nil): selectedID = 0
        case (.previous, nil): selectedID = items.count - 1
        case (.next, let id?): selectedID = (id + 1) % items.count
        case (.previous, let id?): selectedID = (id - 1 + items.count) % items.count
        }
        return selected
    }

    /// Selects one diagnostic; nil clears the selection. An id that does not exist is ignored.
    func select(id: Int?) {
        guard let id else { selectedID = nil; return }
        if items.indices.contains(id) { selectedID = id }
    }
}
