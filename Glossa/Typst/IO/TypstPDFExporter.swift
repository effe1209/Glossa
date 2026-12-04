//
//  TypstPDFExporter.swift
//  Glossa
//
//  What Export PDF writes and how: the name of the file, the check that what is written is a PDF, the atomic
//  replacement (the destination is whole before and after: never half a PDF, never a file that was there taken
//  away by a failed export), and what to tell the reader when the document has no PDF to give. The compiling is
//  elsewhere; the panel and the alerts are `TypstExportPanel` and the host's.
//

import Foundation
import TypstCore

nonisolated enum TypstPDFExporter {
    enum ExportError: Error, Equatable {
        /// What was about to be written does not begin like a PDF.
        case notAPDF
    }

    // MARK: Names

    /// The name Export PDF proposes: the document's, with `.pdf` unless it already ends in it, and with the characters a
    /// file name cannot hold replaced.
    static func fileName(for documentTitle: String) -> String {
        var stem = documentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        stem = String(stem.map { $0 == "/" || $0 == ":" ? "-" : $0 })
        if stem.lowercased().hasSuffix(".pdf") { stem = String(stem.dropLast(4)) }
        stem = stem.trimmingCharacters(in: .whitespaces)
        return (stem.isEmpty ? "Untitled" : stem) + ".pdf"
    }

    // MARK: Writing

    /// Writes `data` to `url`, replacing what is there in one step. The PDF is written to a temporary file first and then moved
    /// into place, so an export that stops half way (a full disk, a lost volume, a crash) leaves the old file as it was, or no file
    /// at all if there was none. A file that is there keeps its permissions, tags and extended attributes.
    static func export(_ data: Data, to url: URL) throws {
        guard data.starts(with: Array("%PDF-".utf8)) else { throw ExportError.notAPDF }
        _ = try TypstFileWriter.write(data, to: url, reusingScratchDir: nil)
    }

    // MARK: When there is no PDF

    /// What to tell the reader when `output` has no PDF, or nil when it has one. A document with errors has none; so does one
    /// that cannot conform to an archival standard, which Typst reports as an error of the document.
    static func problem(with output: TypstCompileOutput, standard: TypstPDFStandard) -> (title: String, message: String)? {
        if let pdf = output.pdf, !pdf.isEmpty { return nil }
        let errors = output.diagnostics.filter { $0.severity == .error }
        let first = errors.first?.message
        if standard.isArchival, let first, first.hasPrefix("PDF/A") || first.contains(standard.title) {
            return ("The document cannot be exported as \(standard.title)", first)
        }
        guard let first else {
            return ("Couldn’t export the PDF", "The document produced no PDF.")
        }
        let count = errors.count
        let summary = count == 1 ? "The document has an error, so there is no PDF to export." : "The document has \(count) errors, so there is no PDF to export."
        return ("Fix the errors first", "\(summary)\n\n\(first)")
    }
}
