//
//  TypstRecoveryStore.swift
//  Glossa
//
//  Local recovery copies of Typst sources that have unsaved changes, kept apart from the user's files so a
//  crash or a kill loses at most the last two seconds. The model is the Markdown note's recovery store
//  (`MarkdownRecoveryStore`): one JSON file per document (`<uuid>.json`, owner-only permissions), written by
//  a serial queue that keeps only the newest intent per document, so typing never waits for the disk and a
//  removal queued behind a checkpoint always wins. The files live in `Recovery/Typst/`, a folder below the
//  Markdown copies, which that store never reads.
//

import Foundation
import os.log

nonisolated final class TypstRecoveryStore: @unchecked Sendable {
    struct Record: Codable, Equatable, Sendable {
        var id: UUID
        /// The tab's title when the copy was made.
        var title: String
        /// The file the text came from, if any. It is never written to.
        var originalURL: URL?
        /// The project folder, once Typst tabs have one; nil for a single file.
        var workspaceRoot: URL?
        var text: String
        var updatedAt: Date
    }

    let directory: URL
    private let queue = DispatchQueue(label: "io.github.effe1209.Glossa.typst-recovery", qos: .utility)
    private enum Pending {
        case checkpoint(Record, (@Sendable (String) -> Void)?)
        case remove
    }
    private let admissionLock = NSLock()
    private var pending: [UUID: Pending] = [:]
    private var drainScheduled = false
    private var lastRecords: [UUID: Record] = [:]
    private let logger = Logger(subsystem: "com.pageflow", category: "TypstRecovery")

    init(directory: URL) { self.directory = directory }

    /// Admission is synchronous; the writer orders saves and removals even when a tab closes before its last
    /// checkpoint reaches the disk.
    func checkpoint(_ record: Record, onFailure: (@Sendable (String) -> Void)? = nil) {
        enqueue(.checkpoint(record, onFailure), for: record.id)
    }

    func remove(_ id: UUID) { enqueue(.remove, for: id) }

    /// Waits for what has been admitted so far. Close and quit use it; typing never does.
    func flush() { queue.sync {} }

    /// Every copy on disk, oldest first. Files that are not a record named after their own id are ignored.
    func load() async -> [Record] {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let files = (try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
                let records = files.filter { $0.pathExtension == "json" }.compactMap { url -> Record? in
                    do {
                        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
                        guard url.lastPathComponent == fileURL(record.id).lastPathComponent else { return nil }
                        return record
                    } catch {
                        logger.error("Could not read a Typst recovery copy: \(error.localizedDescription)")
                        return nil
                    }
                }.sorted { $0.updatedAt < $1.updatedAt }
                continuation.resume(returning: records)
            }
        }
    }

    // MARK: Writing

    private func enqueue(_ operation: Pending, for id: UUID) {
        admissionLock.lock()
        pending[id] = operation
        if !drainScheduled {
            drainScheduled = true
            queue.async { [self] in drain() }
        }
        admissionLock.unlock()
    }

    private func drain() {
        while true {
            admissionLock.lock()
            guard !pending.isEmpty else {
                drainScheduled = false
                admissionLock.unlock()
                return
            }
            let batch = pending
            pending.removeAll(keepingCapacity: true)
            admissionLock.unlock()
            for (id, operation) in batch {
                switch operation {
                case .checkpoint(let record, let onFailure): write(record, onFailure: onFailure)
                case .remove: removeFromDisk(id)
                }
            }
        }
    }

    private func write(_ record: Record, onFailure: (@Sendable (String) -> Void)?) {
        if let previous = lastRecords[record.id], previous.title == record.title, previous.originalURL == record.originalURL,
           previous.workspaceRoot == record.workspaceRoot, previous.text == record.text { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let url = fileURL(record.id)
            try JSONEncoder().encode(record).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            lastRecords[record.id] = record
        } catch {
            logger.error("Could not checkpoint a Typst recovery copy: \(error.localizedDescription)")
            onFailure?("Couldn’t save a recovery copy. Save this document to protect your changes.")
        }
    }

    private func removeFromDisk(_ id: UUID) {
        let url = fileURL(id)
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            lastRecords.removeValue(forKey: id)
        } catch {
            logger.error("Could not remove a Typst recovery copy: \(error.localizedDescription)")
        }
    }

    private func fileURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
}
