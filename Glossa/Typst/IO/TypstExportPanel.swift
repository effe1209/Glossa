//
//  TypstExportPanel.swift
//  Glossa
//
//  The panel Export PDF asks with: where the PDF goes, and which PDF it is (plain, or one of the PDF/A standards, in a
//  menu under the name). It proposes the document's name and folder, and remembers the standard last chosen.
//

import AppKit
import TypstCore
import UniformTypeIdentifiers

@MainActor
enum TypstExportPanel {
    /// Where the last choice of standard is kept.
    static let standardKey = "glossa.typst.pdfStandard"

    static var rememberedStandard: TypstPDFStandard {
        get { TypstPDFStandard(rawValue: UInt32(clamping: UserDefaults.standard.integer(forKey: standardKey))) ?? .standard }
        set { UserDefaults.standard.set(Int(newValue.rawValue), forKey: standardKey) }
    }

    /// Runs the panel for the document called `title` in `directory`; nil if the reader cancels.
    static func runModal(documentTitle title: String, directory: URL?) -> TypstPDFExportFlow.Choice? {
        let panel = NSSavePanel()
        panel.title = "Export PDF"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = TypstPDFExporter.fileName(for: title)
        if let directory { panel.directoryURL = directory }

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: TypstPDFStandard.allCases.map(\.title))
        popup.selectItem(at: TypstPDFStandard.allCases.firstIndex(of: rememberedStandard) ?? 0)
        let label = NSTextField(labelWithString: "Format:")
        let row = NSStackView(views: [label, popup])
        row.orientation = .horizontal
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        panel.accessoryView = row

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let standard = TypstPDFStandard.allCases[max(0, popup.indexOfSelectedItem)]
        rememberedStandard = standard
        return TypstPDFExportFlow.Choice(url: url, standard: standard)
    }
}
