//
//  TypstContent+Export.swift
//  Glossa
//
//  File ▸ Export PDF… for a Typst tab: the real panel and alerts behind `TypstPDFExportFlow`. The text is compiled as it is
//  now (not as it was last saved or last compiled), and the PDF is written atomically where the reader chose.
//

import AppKit
import TypstCore

extension TypstContent {
    /// Gives the tab the store that remembers the folders the reader allowed, and opens again the one of its document.
    func configureFolderAccess() {
        folderAccess = TypstFolderAccessKeeper(grants: .defaults(AppDefaults.store))
        if let url = buffer.url { folderAccess.restore(for: url) }
    }

    /// Hooks export on save to Settings and to the real panel that asks for the folder.
    func configureExportOnSave() {
        exportOnSavePolicy = { (SettingsManager.shared.typstExportsOnSave, SettingsManager.shared.typstPDFStandard) }
        requestFolderAccess = { Self.pickFolder(startingAt: $0, purpose: "write the exported PDF next to this document") }
    }

    /// Asks where to export and as which PDF, then exports. What happened is said by an alert, or, on success, by `pdfExports`.
    func exportPDF() {
        guard !isExportingPDF else { return }
        isExportingPDF = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isExportingPDF = false }
            let seams = TypstPDFExportFlow.Seams(
                choose: { [weak self] in
                    guard let self else { return nil }
                    return TypstExportPanel.runModal(documentTitle: self.documentTitle,
                                                     directory: self.buffer.url?.deletingLastPathComponent())
                },
                compile: { [weak self] standard in
                    guard let compilation = self?.compilation else { throw TypstError.state("the document has not been compiled yet") }
                    return try await compilation.exportPDF(standard: standard)
                },
                tell: { title, message in Self.alert(title, message) })
            if case .exported(let url, let standard, _) = await TypstPDFExportFlow.run(seams) {
                self.pdfExports = TypstPDFExportNotice(name: url.lastPathComponent, standard: standard, token: self.pdfExports.token + 1)
            }
        }
    }

    private static func alert(_ title: String, _ message: String) {
        // A modal in the test host would hold every test behind it.
        guard !TestEnvironment.isRunningTests else { return }
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
