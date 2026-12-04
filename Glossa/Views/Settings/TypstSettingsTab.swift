//
//  TypstSettingsTab.swift
//  Glossa
//
//  Settings pane for Typst documents: the PDF they export, and whether saving a document writes it.
//

import SwiftUI
import TypstCore

struct TypstSettingsTab: View {
    @State private var settingsManager = SettingsManager.shared

    var body: some View {
        @Bindable var settings = settingsManager

        Form {
            Section {
                Picker("PDF format", selection: $settings.typstPDFStandard) {
                    ForEach(TypstPDFStandard.allCases, id: \.self) { standard in
                        Text(standard.title).tag(standard)
                    }
                }
                Toggle("Export PDF on save", isOn: $settings.typstExportsOnSave)
            } header: {
                Text("PDF")
            } footer: {
                Text("When it is on, saving a Typst file also writes its PDF next to it, with the same name. The first time, Glossa may ask you to allow access to the file’s folder. A document with errors leaves the PDF as it was.")
            }
        }
        .formStyle(.grouped)
    }
}
