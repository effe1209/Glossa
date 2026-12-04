//
//  TypstRecoverySession.swift
//  Glossa
//
//  Keeps one Typst tab's unsaved text in the recovery store: a checkpoint every two seconds while the buffer
//  differs from its file, and the copy removed as soon as it does not (saved) or the tab is closed or the
//  app quits with the owner's approval. Whatever is left on disk after a crash is what the next launch
//  offers back.
//

import Foundation

@MainActor
final class TypstRecoverySession {
    private weak var buffer: TypstBuffer?
    private let store: TypstRecoveryStore
    private var id = UUID()
    private var originalURL: URL?
    private var originalTitle: String?
    private var timer: Task<Void, Never>?
    private var hasCheckpoint = false
    private var isRetired = false
    private var didReportFailure = false
    var onFailure: ((String) -> Void)?

    init(buffer: TypstBuffer, store: TypstRecoveryStore, interval: Duration = .seconds(2)) {
        self.buffer = buffer
        self.store = store
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                self?.checkpoint()
            }
        }
    }

    deinit { timer?.cancel() }

    private var title: String {
        if let url = buffer?.url { return url.deletingPathExtension().lastPathComponent }
        return originalTitle ?? "Untitled"
    }

    /// Writes the copy if the buffer has unsaved changes; removes it if it has none.
    func checkpoint() {
        guard !isRetired, let buffer else { return }
        guard buffer.isDirty else {
            clearCheckpoint()
            return
        }
        hasCheckpoint = true
        let record = TypstRecoveryStore.Record(id: id, title: title, originalURL: buffer.url ?? originalURL,
                                               workspaceRoot: nil, text: buffer.text, updatedAt: Date())
        store.checkpoint(record) { [weak self] message in
            Task { @MainActor in
                guard let self, !self.isRetired, !self.didReportFailure, let report = self.onFailure else { return }
                self.didReportFailure = true
                report(message)
            }
        }
    }

    /// Takes over a copy found at launch, so its file is rewritten and removed as the document is saved.
    func adopt(_ record: TypstRecoveryStore.Record) {
        id = record.id
        originalURL = record.originalURL
        originalTitle = record.title
        hasCheckpoint = true
    }

    /// Ordered behind any pending write; a later edit can checkpoint again.
    func clearCheckpoint() {
        guard hasCheckpoint else { return }
        store.remove(id)
        hasCheckpoint = false
    }

    /// Called only after a deliberate close or discard, or an approved quit.
    func retire() {
        isRetired = true
        timer?.cancel()
        timer = nil
        clearCheckpoint()
    }
}
