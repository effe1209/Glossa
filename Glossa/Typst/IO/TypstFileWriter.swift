//
//  TypstFileWriter.swift
//  Glossa
//
//  Writes a Typst file the way the Markdown editor writes a note: the bytes the user opened come
//  back byte-clean (encoding, byte-order mark, line endings: `TextFileCodec`), and the file is
//  replaced atomically, keeping the destination's permissions, Finder tags and extended attributes.
//
//  This is a copy of `MarkdownDocumentManager.writeData` and of the encoding step of
//  `MarkdownFileSession`, on purpose: the Markdown files stay untouched, and a shared extraction is a
//  possible later refactor, not part of this one. The writer is a pure function of its inputs and runs
//  on any thread; ordering of several saves and the buffer's state are `TypstBuffer`'s job.
//

import Foundation
import os.log

/// Everything one save needs, captured on the main actor so the physical write can run anywhere.
nonisolated struct TypstSavePlan: Sendable {
    /// Grows with every plan a buffer makes; a result is applied only if it is newer than the last
    /// one applied.
    let sequence: UInt64
    let text: String
    let fidelity: TextFileFidelity
    let url: URL
    /// A scratch folder an earlier save returned, reused while it still exists.
    let reusingScratchDirectory: URL?
}

nonisolated struct TypstSaveResult: Sendable {
    let sequence: UInt64
    let url: URL
    /// The text that was written (what the file now holds), which may be older than the buffer's.
    let writtenText: String
    /// The fidelity after the write: a downgrade to UTF-8 is recorded, damaged-UTF-8 is cleared.
    let fidelity: TextFileFidelity
    let modificationDate: Date
    let scratchDirectory: URL
    /// True when the text could not be written in the file's original 8-bit encoding and went out as
    /// UTF-8 instead.
    let downgradedToUTF8: Bool
}

nonisolated enum TypstFileWriter {
    private static let signposter = OSSignposter(logHandle: OSLog(subsystem: "com.pageflow", category: "Saving"))

    /// Encodes the plan's text with its fidelity and replaces the file.
    static func save(_ plan: TypstSavePlan) throws -> TypstSaveResult {
        let encoded = TextFileCodec.encode(plan.text, fidelity: plan.fidelity)
        let written = try write(encoded.data, to: plan.url, reusingScratchDir: plan.reusingScratchDirectory)
        var fidelity = plan.fidelity
        if encoded.downgradedToUTF8 { fidelity.savedAsDowngradedUTF8 = true }
        fidelity.mixedLineEndings = encoded.mixedLineEndings
        fidelity.replacedInvalidUTF8 = false   // what was written is valid UTF-8
        return TypstSaveResult(
            sequence: plan.sequence, url: plan.url, writtenText: plan.text, fidelity: fidelity,
            modificationDate: written.modDate, scratchDirectory: written.scratchDir,
            downgradedToUTF8: encoded.downgradedToUTF8)
    }

    /// Metadata-preserving atomic save-back: write to a same-volume temporary file, then
    /// `replaceItemAt` inside an `NSFileCoordinator`, which keeps the destination's POSIX permissions,
    /// Finder tags and extended attributes (a bare atomic write keeps none of them). A path that does
    /// not exist yet (Save As) is moved into place.
    ///
    /// `reusingScratchDir`: a scratch directory a previous call returned, reused while it exists
    /// (creating one is a sandbox round trip, the main fixed cost of a small save). The temporary file
    /// has a unique name, so two saves at once cannot collide, and is consumed by the replace or
    /// removed on failure. The scratch directory lives in the system's temporary items, so a crash can
    /// never leave a stray file in the user's folder.
    static func write(_ data: Data, to url: URL, reusingScratchDir: URL?) throws -> (modDate: Date, scratchDir: URL) {
        let state = signposter.beginInterval("typst.write")
        defer { signposter.endInterval("typst.write", state) }
        let fileManager = FileManager.default
        let scratchDir: URL
        if let reusingScratchDir, fileManager.fileExists(atPath: reusingScratchDir.path) {
            scratchDir = reusingScratchDir
        } else {
            scratchDir = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        }
        let tempURL = scratchDir.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        // A plain write: the atomicity comes from `replaceItemAt`, a second atomic write here would
        // only add a rename.
        try data.write(to: tempURL)

        var coordinatorError: NSError?
        var ioError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { destination in
            do {
                if fileManager.fileExists(atPath: destination.path) {
                    _ = try fileManager.replaceItemAt(destination, withItemAt: tempURL)
                } else {
                    try fileManager.moveItem(at: tempURL, to: destination)
                }
            } catch {
                ioError = error
            }
        }
        if coordinatorError != nil || ioError != nil { try? fileManager.removeItem(at: tempURL) }
        if let coordinatorError { throw coordinatorError }
        if let ioError { throw ioError }

        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        return ((attributes?[.modificationDate] as? Date) ?? Date(), scratchDir)
    }
}
