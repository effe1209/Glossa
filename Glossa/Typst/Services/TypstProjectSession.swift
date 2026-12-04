//
//  TypstProjectSession.swift
//  Glossa
//
//  What a project tab keeps between launches, and how it comes back. The tab's state is written into the folder's
//  `TypstWorkspaceRecord` (the files open beside the main one, in order, the file in front, the cursor of each, and
//  how the tab was laid out), and read back as a `Plan` that is tolerant of a folder that changed meanwhile: a file
//  that is gone, is not text, or lies outside the folder is dropped, never an error.
//
//  The main file is not listed among the open files: it is always open, and its own cursor and preview are kept by
//  `DocumentStateStore` like any file.
//

import Foundation

enum TypstProjectSession {
    /// The tab as the record remembers it.
    struct Snapshot: Equatable {
        /// The files open, in order, from the root; the main file is not among them.
        var openFiles: [String]
        var activeFile: String
        var cursors: [String: Int]
        var layout: String
        var sourceFraction: Double
        var explorerWidth: Double
        var explorerIsVisible: Bool
    }

    /// What to do to a project that has just been opened.
    struct Plan: Equatable {
        /// Files to open beside the main one, in order.
        var files: [String] = []
        /// The file to bring to the front; nil leaves the main file there.
        var active: String?
        var cursors: [String: Int] = [:]
        var layout: String?
        var sourceFraction: Double?
        var explorerWidth: Double?
        var explorerIsVisible: Bool?
    }

    /// Writes `snapshot` into `record`, keeping what the record holds about files that are not open now (their
    /// preview place, their cursor).
    static func write(_ snapshot: Snapshot, into record: inout TypstWorkspaceRecord) {
        record.openFiles = snapshot.openFiles
        record.activeFile = snapshot.activeFile
        for (path, offset) in snapshot.cursors {
            var state = record.files[path] ?? TypstWorkspaceRecord.FileState()
            state.cursorOffset = offset
            record.files[path] = state
        }
        record.layout = snapshot.layout
        record.sourceFraction = snapshot.sourceFraction
        record.explorerWidth = snapshot.explorerWidth
        record.explorerIsVisible = snapshot.explorerIsVisible
    }

    /// What `record` asks for, with the files `isOpenable` refuses left out.
    static func plan(from record: TypstWorkspaceRecord, main: String, isOpenable: (String) -> Bool) -> Plan {
        var plan = Plan()
        var seen: Set<String> = [main]
        for path in record.openFiles where !seen.contains(path) {
            seen.insert(path)
            guard isOpenable(path) else { continue }
            plan.files.append(path)
            if let offset = record.files[path]?.cursorOffset, offset >= 0 { plan.cursors[path] = offset }
        }
        if let active = record.activeFile, active != main, plan.files.contains(active) { plan.active = active }
        plan.layout = record.layout
        plan.sourceFraction = record.sourceFraction.flatMap { $0.isFinite ? $0 : nil }
        plan.explorerWidth = record.explorerWidth.flatMap { $0.isFinite ? $0 : nil }
        plan.explorerIsVisible = record.explorerIsVisible
        return plan
    }
}

extension TypstProjectFiles {
    /// The files and cursors of this tab, for `TypstProjectSession.Snapshot`.
    var sessionState: (openFiles: [String], active: String, cursors: [String: Int]) {
        var cursors: [String: Int] = [:]
        for (path, buffer) in openBuffers where path != main { cursors[path] = buffer.cursorOffset }
        return (order.filter { $0 != main }, active, cursors)
    }
}
