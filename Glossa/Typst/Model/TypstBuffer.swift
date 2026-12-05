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
        keptAfterMissingFile || text.utf8.count != savedText.utf8.count || text != savedText
    }

    /// The file was deleted or moved and its text was kept open: it counts as unsaved until a save writes
    /// the file back.
    private(set) var keptAfterMissingFile = false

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

    /// Gives the buffer new text, set apart from the editor's typing, so that Undo brings the old text back (and Redo this one again).
    func replaceTextUndoably(_ newText: String, actionName: String) {
        let old = text
        replaceText(newText)
        undo.manager.registerUndo(withTarget: self) { target in target.replaceTextUndoably(old, actionName: actionName) }
        undo.manager.setActionName(actionName)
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
        keptAfterMissingFile = false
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

    // MARK: Changes made outside Glossa

    /// What the disk check needs of the buffer, as plain values to hand to a background read.
    struct DiskProbe: Sendable, Equatable {
        let url: URL
        let referenceDate: Date?
    }

    /// What the disk holds now.
    enum DiskObservation: Sendable {
        /// The modification date is the one the buffer knows.
        case unchanged
        /// A different date, with the file's text and the date (read once, off the main actor).
        case modified(Loaded)
        case missing
        /// The file cannot be read now (a lost volume, a permission, binary content): nothing is decided.
        case unreadable
    }

    /// What to do about it.
    enum DiskDisposition {
        case none
        /// The date moved but the text is what the buffer last saw: only the reference is updated.
        case acknowledge(Date?)
        /// The buffer is clean: take the new text.
        case reload(Loaded)
        /// The buffer has unsaved changes and the file changed under them: ask.
        case conflict(Loaded)
        /// The file is gone.
        case missing
    }

    /// The file to look at, or nil for an untitled buffer or one that never saw its file's date.
    func diskProbe() -> DiskProbe? {
        guard let url, referenceModificationDate != nil else { return nil }
        return DiskProbe(url: url, referenceDate: referenceModificationDate)
    }

    /// Reads the disk for `probe`. Pure: safe off the main actor. The file is read only when its date moved.
    nonisolated static func observe(_ probe: DiskProbe) -> DiskObservation {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: probe.url.path) else {
            return FileManager.default.fileExists(atPath: probe.url.path) ? .unreadable : .missing
        }
        let date = attributes[.modificationDate] as? Date
        if date == probe.referenceDate { return .unchanged }
        guard let loaded = try? read(from: probe.url) else { return .unreadable }
        return .modified(loaded)
    }

    /// Decides what an observation means for the buffer as it is now. An observation made for an older
    /// reference (a save landed meanwhile) means nothing.
    func disposition(of observation: DiskObservation, for probe: DiskProbe) -> DiskDisposition {
        guard probe.url == url, probe.referenceDate == referenceModificationDate else { return .none }
        switch observation {
        case .unchanged, .unreadable: return .none
        case .missing: return keptAfterMissingFile ? .none : .missing
        case .modified(let loaded):
            if loaded.text == savedText { return .acknowledge(loaded.modificationDate) }
            return isDirty ? .conflict(loaded) : .reload(loaded)
        }
    }

    /// The disk's version replaces the buffer: text, fidelity and reference. The undo history goes with
    /// the text it was made for.
    func reload(from loaded: Loaded) {
        text = loaded.text
        savedText = loaded.text
        fidelity = loaded.fidelity
        referenceModificationDate = loaded.modificationDate
        keptAfterMissingFile = false
        undo.manager.removeAllActions()
        onTextChange?(loaded.text)
    }

    /// The reader keeps their version over a change on disk, or the disk's date was a touch: the buffer
    /// remembers the date so the same change is not asked about again. Its own text is untouched.
    func acknowledgeDisk(date: Date?) { referenceModificationDate = date }

    /// The file is gone and its text stays open: unsaved, so closing still asks and a save writes it back.
    func keepAfterMissingFile() { keptAfterMissingFile = true }
}
