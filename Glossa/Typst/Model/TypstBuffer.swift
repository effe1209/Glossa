//
//  TypstBuffer.swift
//  Glossa
//
//  One Typst source file open for editing: its text, the byte-level fidelity it was read with, whether
//  it has unsaved changes, the file's modification date as last seen, and its undo stack.
//
//  The text is always `\n`-normalized (`TextFileCodec`), the form the editor and the compiler see; the
//  original encoding and line endings are kept in `fidelity` and re-applied on save, so a file written
//  elsewhere comes back byte-clean. Reading and writing take a URL and never open or close access to
//  it: whoever holds the file's security scope (the tab's content) must hold it around `read` and
//  `save`.
//
//  A save is three steps so the physical write can run off the main actor: `makeSavePlan()` (here),
//  `TypstFileWriter.save(plan)` (anywhere), `didSave(result)` (here). `save(to:)` does all three
//  synchronously. A result is applied only if it is newer than the last one applied.
//

import Foundation
import Observation

@MainActor
@Observable
final class TypstBuffer {
    enum LoadError: Error, Equatable {
        /// A zero byte early in the file and no byte-order mark: not text, and saving it would corrupt it.
        case notText
    }

    enum SaveError: Error, Equatable {
        /// An untitled buffer saved without a destination.
        case noDestination
    }

    /// What reading a file gives, computed without touching the buffer so it can run off the main actor.
    struct Loaded: Sendable {
        let text: String
        let fidelity: TextFileFidelity
        let modificationDate: Date?
        let byteCount: Int
    }

    /// Where the file lives; nil while untitled.
    private(set) var url: URL?
    /// The current text, `\n`-normalized.
    private(set) var text: String
    /// Where the cursor is in `text` (UTF-16 offset), kept by the editor so it can be remembered.
    @ObservationIgnored var cursorOffset = 0
    /// Called with the new text after every change `replaceText` makes.
    @ObservationIgnored var onTextChange: ((String) -> Void)?
    private(set) var fidelity: TextFileFidelity
    /// The file's modification date when this buffer last read or wrote it (the reference for
    /// noticing an outside change); nil for an untitled buffer.
    private(set) var referenceModificationDate: Date?
    /// Set once bytes went to disk in another encoding than they were read in (a UTF-16/32 source
    /// written as UTF-8, or a character an 8-bit encoding cannot hold). Shown as a note, never silent.
    private(set) var encodingWasDowngraded = false
    /// The text the file holds as far as this buffer knows (what was read or last written).
    private(set) var savedText: String

    let undo = UndoAvailabilityMirror()

    @ObservationIgnored private var scratchDirectory: URL?
    @ObservationIgnored private var nextSequence: UInt64 = 0
    @ObservationIgnored private var lastAppliedSequence: UInt64 = 0

    /// An untitled buffer.
    init(text: String = "", fidelity: TextFileFidelity = .utf8LF) {
        let normalized = Self.normalized(text)
        self.text = normalized
        self.savedText = normalized
        self.fidelity = fidelity
    }

    /// A buffer for an existing file, from what `read(from:)` returned.
    init(url: URL, loaded: Loaded) {
        self.url = url
        self.text = loaded.text
        self.savedText = loaded.text
        self.fidelity = loaded.fidelity
        self.referenceModificationDate = loaded.modificationDate
    }

    /// Reads and decodes the file. Throws `LoadError.notText` for binary data, or the file system's
    /// error. Pure: safe to call from any thread.
    nonisolated static func read(from url: URL) throws -> Loaded {
        let data = try Data(contentsOf: url)
        guard !TextFileCodec.looksBinary(data) else { throw LoadError.notText }
        let decoded = TextFileCodec.decode(data)
        // Stat the path fresh: `URL.resourceValues` caches on the URL and would never show a later change.
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return Loaded(text: decoded.text, fidelity: decoded.fidelity, modificationDate: date, byteCount: data.count)
    }

    convenience init(contentsOf url: URL) throws {
        self.init(url: url, loaded: try Self.read(from: url))
    }

    // MARK: State

    /// Whether the text differs from what the file holds.
    var isDirty: Bool {
        text.utf8.count != savedText.utf8.count || text != savedText
    }

    /// An untitled buffer has nowhere to save yet.
    var needsSaveAs: Bool { url == nil }

    /// A file read with damaged UTF-8 shows each bad byte as U+FFFD; saving writes that character, so
    /// the host asks before the first save.
    var needsOverwriteConfirmation: Bool { fidelity.replacedInvalidUTF8 }

    // MARK: Editing

    /// Replaces the text (from the editor). Stray `\r` are folded to `\n`, the form the buffer keeps.
    func replaceText(_ newText: String) {
        let normalized = Self.normalized(newText)
        guard normalized != text else { return }
        text = normalized
        onTextChange?(normalized)
    }

    private static func normalized(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    // MARK: Saving

    /// Captures a save of the current text to `destination`, or to the buffer's own file. Nil when
    /// there is neither.
    func makeSavePlan(to destination: URL? = nil) -> TypstSavePlan? {
        guard let target = destination ?? url else { return nil }
        nextSequence += 1
        // A scratch folder is reusable only for the file it served.
        let scratch = target == url ? scratchDirectory : nil
        return TypstSavePlan(sequence: nextSequence, text: text, fidelity: fidelity, url: target, reusingScratchDirectory: scratch)
    }

    /// Applies a finished write. Returns false, changing nothing, when a newer save has already been
    /// applied. The buffer is dirty afterwards if its text moved on while the write ran.
    @discardableResult
    func didSave(_ result: TypstSaveResult) -> Bool {
        guard result.sequence > lastAppliedSequence else { return false }
        lastAppliedSequence = result.sequence
        url = result.url
        savedText = result.writtenText
        fidelity = result.fidelity
        referenceModificationDate = result.modificationDate
        scratchDirectory = result.scratchDirectory
        if result.downgradedToUTF8 || result.fidelity.savedAsDowngradedUTF8 { encodingWasDowngraded = true }
        return true
    }

    /// Writes the current text, synchronously, to `destination` or the buffer's own file.
    @discardableResult
    func save(to destination: URL? = nil) throws -> TypstSaveResult {
        guard let plan = makeSavePlan(to: destination) else { throw SaveError.noDestination }
        let result = try TypstFileWriter.save(plan)
        didSave(result)
        return result
    }
}
