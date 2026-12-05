//
//  TypstSettingsTab.swift
//  Glossa
//
//  Settings pane for Typst documents: the PDF they export, whether saving a document writes it, and whether packages are downloaded.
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

            Section {
                Toggle("Download packages", isOn: $settings.typstAllowsPackageDownloads)
            } header: {
                Text("Packages")
            } footer: {
                Text("A document that imports a package from the Typst registry (@preview/…) needs it on this Mac. With this on, Glossa downloads it the first time and keeps it. With it off, only packages already kept are used, and any other is reported as missing because of offline mode.")
            }
        }
        .formStyle(.grouped)
    }
}
