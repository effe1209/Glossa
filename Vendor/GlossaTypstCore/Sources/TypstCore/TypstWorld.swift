//
//  TypstWorld.swift
//  TypstCore
//
//  A project being compiled: its folder, its unsaved text, and the last good preview.
//  Paths are relative to the project folder, with `/` separators.
//

import Foundation
import GlossaTypstCore

public final class TypstWorld: @unchecked Sendable {
    // The engine is held so the fonts and packages outlive every world made from it.
    private let engine: TypstEngine
    private let handle: OpaquePointer

    init(engine: TypstEngine, handle: OpaquePointer) {
        self.engine = engine
        self.handle = handle
    }

    deinit {
        gt_world_free(handle)
    }

    /// Chooses another main file.
    public func setMain(_ path: String) throws {
        try take(withUTF8(path) { gt_world_set_main(handle, $0, $1) })
    }

    /// Replaces a file's contents with `text`, in memory only: the file on disk is not touched.
    public func setOverlay(path: String, text: String) throws {
        try take(withUTF8(path, text) { p, pl, t, tl in gt_world_set_overlay(handle, p, pl, t, tl) })
    }

    /// Drops the unsaved text of a file: it is read from disk again.
    public func removeOverlay(path: String) throws {
        try take(withUTF8(path) { gt_world_remove_overlay(handle, $0, $1) })
    }

    /// Says a file changed on disk, so it is read again. Unsaved text on it stays.
    public func invalidate(path: String) throws {
        try take(withUTF8(path) { gt_world_invalidate(handle, $0, $1) })
    }

    /// Compiles the project to a PDF. Not cancellable: it returns when done.
    ///
    /// A document with errors is a normal result (no PDF, diagnostics that say why). This throws
    /// only if the call itself failed. `generation` comes back unchanged in the output.
    public func compile(generation: UInt64) throws -> TypstCompileOutput {
        try read(gt_world_compile(handle, generation))
    }

    /// Compiles the project's current text and makes its PDF as `standard`: what Export PDF writes. The output is
    /// a compilation's: no PDF and diagnostics for a document with errors, which for an archival standard include
    /// what keeps the document from conforming to it. The PDF carries the time it was made.
    public func exportPDF(standard: TypstPDFStandard, generation: UInt64) throws -> TypstCompileOutput {
        try read(gt_world_export_pdf(handle, generation, standard.rawValue))
    }

    private func read(_ output: GtCompileOutput) throws -> TypstCompileOutput {
        defer { gt_compile_output_free(output) }
        if let error = TypstError(status: output.status, message: string(of: output.error)) {
            throw error
        }
        let pdf = data(of: output.pdf)
        return TypstCompileOutput(
            generation: output.generation,
            pdf: pdf.isEmpty ? nil : pdf,
            pageCount: Int(output.pages),
            diagnostics: try decode(DiagnosticsReply.self, from: data(of: output.diagnostics)).diagnostics,
            duration: .microseconds(Int64(clamping: output.duration_micros))
        )
    }

    /// What a click at (`x`, `y`) points on `page` of the last good preview leads to (pages from 1,
    /// points from the top-left), or nil for nowhere. The preview is kept while the source has
    /// errors and is resolved against the source as it is now: exact for text the edits did not touch.
    public func jump(fromClickOnPage page: Int, x: Double, y: Double) throws -> TypstJump? {
        guard page > 0, let page = UInt32(exactly: page) else { return nil }
        let reply = try take(gt_world_jump_from_click(handle, page, x, y))
        return try decode(JumpReply.self, from: reply).target?.jump
    }

    /// Where the text at byte `byteOffset` of `file` is in the last good preview: empty when it is
    /// not a place the layout kept. The precision is a line of text, not a word.
    public func previewPositions(file: String, byteOffset: Int) throws -> [TypstPreviewPosition] {
        guard byteOffset >= 0 else { return [] }
        let reply = try take(withUTF8(file) { gt_world_jump_from_cursor(handle, $0, $1, UInt(byteOffset)) })
        return try decode(PositionsReply.self, from: reply).positions.map {
            TypstPreviewPosition(page: $0.page, x: $0.x, y: $0.y)
        }
    }

    /// What can be typed at byte `byteOffset` of `file`, narrowed to what was typed since the start of the
    /// word, or nil when there is nothing to offer. It reads the world's current text of the file, so the
    /// unsaved text must have been set as an overlay first. `explicit` is for a completion asked for with a
    /// key rather than one that came from typing.
    public func completions(file: String, byteOffset: Int, explicit: Bool = false) throws -> TypstCompletions? {
        guard byteOffset >= 0 else { return nil }
        let reply = try take(withUTF8(file) { gt_world_complete(handle, $0, $1, UInt(byteOffset), explicit ? 1 : 0) })
        guard let found = try decode(CompletionsReply.self, from: reply).completions else { return nil }
        return TypstCompletions(fromByteOffset: found.from, items: found.items)
    }
}

// MARK: - Replies

/// Replies carry a version; one this wrapper does not know is refused rather than half-read.
private let supportedReplyVersion = 1

func decode<T: Decodable & Versioned>(_ type: T.Type, from data: Data) throws -> T {
    let value: T
    do {
        value = try JSONDecoder().decode(T.self, from: data)
    } catch {
        throw TypstError.malformedReply("\(error)")
    }
    guard value.version == supportedReplyVersion else {
        throw TypstError.malformedReply("reply version \(value.version), expected \(supportedReplyVersion)")
    }
    return value
}

protocol Versioned { var version: Int { get } }

struct DiagnosticsReply: Decodable, Versioned {
    let version: Int
    let diagnostics: [TypstDiagnostic]
}

struct PositionsReply: Decodable, Versioned {
    struct Position: Decodable { let page: Int; let x: Double; let y: Double }
    let version: Int
    let positions: [Position]
}

struct CompletionsReply: Decodable, Versioned {
    struct Found: Decodable { let from: Int; let items: [TypstCompletion] }
    let version: Int
    let completions: Found?
}

struct SpansReply: Decodable, Versioned {
    let version: Int
    let spans: [TypstHighlightSpan]
}

struct JumpReply: Decodable, Versioned {
    struct Target: Decodable {
        let kind: String
        let file: String?
        let package: String?
        let offset: Int?
        let url: String?
        let page: Int?
        let x: Double?
        let y: Double?

        /// Nil for a kind this wrapper does not know, which then reads as nowhere.
        var jump: TypstJump? {
            switch kind {
            case "source":
                guard let file, let offset else { return nil }
                return .source(file: file, package: package, byteOffset: offset)
            case "url":
                return url.map(TypstJump.url)
            case "page":
                guard let page, let x, let y else { return nil }
                return .page(TypstPreviewPosition(page: page, x: x, y: y))
            default:
                return nil
            }
        }
    }

    let version: Int
    let target: Target?
}
