//
//  TypstSettingsTab.swift
//  Glossa
//
//  Settings pane for Typst documents: the PDF they export, whether saving a document writes it, and whether packages are downloaded.
//

import AppKit
import SwiftUI
import TypstCore

struct TypstSettingsTab: View {
    @State private var settingsManager = SettingsManager.shared
    @State private var cache = TypstPackageCacheModel()
    @State private var confirmsClearing = false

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

            Section {
                LabeledContent("Kept") {
                    Text(cache.entries.isEmpty ? "Nothing" : "\(cache.entries.count) \(cache.entries.count == 1 ? "package" : "packages"), \(Self.size(cache.totalBytes))")
                        .foregroundStyle(.secondary)
                }
                if !cache.entries.isEmpty {
                    DisclosureGroup("Packages") {
                        ForEach(cache.entries) { entry in
                            LabeledContent {
                                HStack(spacing: 8) {
                                    Text(Self.size(entry.bytes)).foregroundStyle(.secondary)
                                    Button { Task { await cache.remove(entry) } } label: { Image(systemName: "trash") }
                                        .buttonStyle(.borderless)
                                        .help("Remove \(entry.spec) from the cache")
                                        .accessibilityLabel("Remove \(entry.spec)")
                                }
                            } label: {
                                Text("\(entry.name) \(entry.version)")
                            }
                        }
                    }
                }
                HStack {
                    Button("Show Cache in Finder") { if let root = cache.cache?.root { Self.reveal(root) } }
                    Button("Show My Packages in Finder") { if let folder = cache.localFolderToShow() { Self.reveal(folder) } }
                    Spacer()
                    Button("Clear Cache…", role: .destructive) { confirmsClearing = true }
                        .disabled(cache.entries.isEmpty)
                }
            } header: {
                Text("Package cache")
            } footer: {
                Text("Packages Glossa downloaded are kept here so documents work without a connection. Removing one is safe: a document that needs it downloads it again, if downloads are on. Put your own packages in My Packages as local/name/version, and use them as @local/name:version.")
            }
        }
        .formStyle(.grouped)
        .task { await cache.reload() }
        // A document that compiles again may download what was just removed: look again when the window is used and a moment after a change.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in Task { await cache.reload() } }
        .onReceive(NotificationCenter.default.publisher(for: TypstPackageEnvironment.changedNotification)) { _ in
            Task {
                try? await Task.sleep(for: .seconds(3))
                await cache.reload()
            }
        }
        .confirmationDialog("Clear the package cache?", isPresented: $confirmsClearing) {
            Button("Clear Cache", role: .destructive) { Task { await cache.clear() } }
        } message: {
            Text("The downloaded packages are removed. Documents that use them download them again the next time they compile, if downloads are on.")
        }
    }

    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private static func reveal(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}
