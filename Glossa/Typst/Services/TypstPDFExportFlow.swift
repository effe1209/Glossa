//
//  TypstPDFExportFlow.swift
//  Glossa
//
//  What happens when someone exports the PDF: choose where it goes and as which PDF (a plain one or PDF/A), compile the
//  text as it is now, and write the file atomically. The ways it can go are decided here, apart from any window, so they
//  can be tested: the reader cancels, the document has errors, it cannot conform to the chosen standard, the compiler says
//  something is wrong, the file cannot be written. The panel and the alerts are handed in as closures.
//

import Foundation
import TypstCore

@MainActor
struct TypstPDFExportFlow {
    struct Choice: Equatable {
        let url: URL
        let standard: TypstPDFStandard
    }

    enum Outcome: Equatable {
        case exported(url: URL, standard: TypstPDFStandard, pages: Int)
        /// The reader backed out: nothing to say.
        case cancelled
        /// Something went wrong and the reader has been told.
        case failed
    }

    struct Seams {
        /// Where and as which PDF, or nil if the reader cancels.
        var choose: () -> Choice?
        /// Compiles the text as it is now and makes its PDF.
        var compile: (TypstPDFStandard) async throws -> TypstCompileOutput
        var write: (Data, URL) throws -> Void = { try TypstPDFExporter.export($0, to: $1) }
        /// A message for the reader: a title and what to do.
        var tell: (_ title: String, _ message: String) -> Void
    }

    static func run(_ seams: Seams) async -> Outcome {
        guard let choice = seams.choose() else { return .cancelled }

        let output: TypstCompileOutput
        do {
            output = try await seams.compile(choice.standard)
        } catch {
            seams.tell("Couldn’t export the PDF", message(for: error))
            return .failed
        }
        if let problem = TypstPDFExporter.problem(with: output, standard: choice.standard) {
            seams.tell(problem.title, problem.message)
            return .failed
        }
        guard let pdf = output.pdf else { return .failed }   // `problem` has said so
        do {
            try seams.write(pdf, choice.url)
        } catch {
            seams.tell("Couldn’t write “\(choice.url.lastPathComponent)”", message(for: error))
            return .failed
        }
        return .exported(url: choice.url, standard: choice.standard, pages: output.pageCount)
    }

    private static func message(for error: Error) -> String {
        if let error = error as? TypstError { return String(describing: error) }
        return (error as NSError).localizedDescription
    }
}
