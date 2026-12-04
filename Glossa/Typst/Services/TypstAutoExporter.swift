//
//  TypstAutoExporter.swift
//  Glossa
//
//  "Export PDF on save": after a Typst file is saved, its PDF is written next to it, named like it (`Report.typ` →
//  `Report.pdf`), in the PDF format chosen in Settings. It runs behind the save, which never waits for it:
//  saves that come close together are one export that starts again once (the last text wins), a document with errors
//  leaves the PDF that is there and says so once (not at every save while the error stays), and when the system
//  does not let the app write next to the file the reader is asked once, for the folder, and a refusal is not asked
//  again. The compiling, the panel and the toast are handed in as closures, so the rules can be tested.
//

import Foundation
import TypstCore

@MainActor
final class TypstAutoExporter {
    enum Event: Equatable {
        /// The PDF at this place is up to date.
        case exported(URL)
        /// The PDF was not updated, and why, in a few words.
        case failed(String)
    }

    struct Seams {
        /// Whether the setting is on, and the format chosen. Read at every save: switching it off or changing it counts at once.
        var policy: () -> (enabled: Bool, standard: TypstPDFStandard)
        /// Compiles the text as it is now and makes its PDF.
        var compile: (TypstPDFStandard) async throws -> TypstCompileOutput
        var write: (Data, URL) throws -> Void = { try TypstPDFExporter.export($0, to: $1) }
        /// Asks the reader to allow `folder`; the folder they allowed, or nil if they refuse.
        var requestFolderAccess: (_ folder: URL) -> URL?
        var notify: (Event) -> Void
    }

    private let seams: Seams
    private var isRunning = false
    private var again: URL?
    private var isStopped = false
    /// A refusal of the folder is not asked again in this session.
    private var declinedFolderAccess = false
    /// The last failure said, so the same one is not said at every save.
    private var lastFailure: String?

    init(_ seams: Seams) { self.seams = seams }

    /// Where the PDF of the source at `url` goes: beside it, with the same name.
    static func destination(for url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("pdf") }

    /// The source at `url` has just been saved. Nothing happens if the setting is off.
    func documentSaved(at url: URL) {
        guard !isStopped, seams.policy().enabled else { return }
        if isRunning {
            again = url
            return
        }
        isRunning = true
        // The task keeps the exporter alive while it works; it ends by itself.
        Task { await run(url) }
    }

    /// The tab is going away: nothing more is exported, and nothing is said.
    func stop() { isStopped = true }

    private func run(_ first: URL) async {
        var next: URL? = first
        while let url = next, !isStopped {
            again = nil
            await export(for: url)
            next = again
        }
        isRunning = false
    }

    private func export(for source: URL) async {
        let (enabled, standard) = seams.policy()
        guard enabled else { return }   // switched off while it waited
        let destination = Self.destination(for: source)

        let output: TypstCompileOutput
        do {
            output = try await seams.compile(standard)
        } catch {
            if !isStopped { fail("couldn’t compile", for: error) }
            return
        }
        guard !isStopped else { return }
        if let problem = TypstPDFExporter.problem(with: output, standard: standard) {
            say(.failed(problem.title))
            return
        }
        guard let pdf = output.pdf else { return }

        do {
            try seams.write(pdf, destination)
        } catch {
            guard !declinedFolderAccess else {
                say(.failed("no access to the folder to write “\(destination.lastPathComponent)”"))
                return
            }
            // The system may not allow writing here yet: ask for the folder once, and try again.
            let folder = destination.deletingLastPathComponent()
            guard let granted = seams.requestFolderAccess(folder), TypstImageInsertion.covers(granted, folder) else {
                declinedFolderAccess = true
                say(.failed("no access to the folder to write “\(destination.lastPathComponent)”"))
                return
            }
            do {
                try seams.write(pdf, destination)
            } catch {
                say(.failed("couldn’t write “\(destination.lastPathComponent)”"))
                return
            }
        }
        lastFailure = nil
        seams.notify(.exported(destination))
    }

    private func fail(_ reason: String, for error: Error) {
        let detail = (error as? TypstError).map { String(describing: $0) } ?? (error as NSError).localizedDescription
        say(.failed("\(reason): \(detail)"))
    }

    /// Says a failure, unless it is the one just said.
    private func say(_ event: Event) {
        guard case .failed(let reason) = event else { return }
        guard reason != lastFailure else { return }
        lastFailure = reason
        seams.notify(event)
    }
}
