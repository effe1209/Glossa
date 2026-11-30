//
//  TypstDiagnosticKind.swift
//  Glossa
//
//  Recognises the problems the app can do something about. Typst reports them as plain text, so this
//  reads the message: anchored at its start, so a document that calls `panic("file not found")` is
//  not taken for a missing file. The wording is Typst 0.15.1's (pinned with the core); the tests build
//  every case from a real compilation, so a different wording on an upgrade fails there, not silently.
//

import Foundation
import TypstCore

/// What a diagnostic is about, when it is one the app can help with.
nonisolated enum TypstDiagnosticKind: Equatable, Sendable {
    /// A file the document reads does not exist. `searchedAt` is the full path Typst looked at.
    case missingFile(searchedAt: String?)
    /// A file exists but may not be read: it resolves outside the project folder.
    case accessDenied
    /// A package is not available (for instance not in `@local`). `spec` is `@namespace/name:version`.
    case packageNotFound(spec: String?)
    /// A `@preview` package is not in the cache and downloads are off.
    case packageOffline
    /// A download was tried and failed. `reason` is what the network layer said.
    case packageDownloadFailed(reason: String?)
    /// A font family the document names is not installed. Typst lowercases the name.
    case unknownFont(family: String)
    /// Anything else: shown as the message says.
    case other
}

/// What the user can be offered for a kind. Wording and behavior belong to the interface.
nonisolated enum TypstQuickAction: Equatable, Sendable {
    /// Choose the file and either copy it into the project or fix the path.
    case locateFile
    /// Grant access to the folder that holds a single opened file (sandbox).
    case allowFolderAccess
    /// Compile again, for a package that may now be available.
    case retry
    /// Open the font settings.
    case openFontSettings
}

nonisolated extension TypstDiagnosticKind {
    init(message: String) {
        if message.hasPrefix("file not found (searched at "), message.hasSuffix(")") {
            let path = message.dropFirst("file not found (searched at ".count).dropLast()
            self = .missingFile(searchedAt: path.isEmpty ? nil : String(path))
        } else if message == "file not found" {
            self = .missingFile(searchedAt: nil)
        } else if message == "failed to load file (access denied)" || message == "access denied" {
            self = .accessDenied
        } else if message.hasPrefix("failed to download package (offline mode") {
            self = .packageOffline
        } else if message.hasPrefix("failed to download package") {
            let reason = Self.parenthesized(message, after: "failed to download package")
            self = .packageDownloadFailed(reason: reason)
        } else if message.hasPrefix("package not found") {
            let reason = Self.parenthesized(message, after: "package not found")
            let spec = reason?.hasPrefix("searched for ") == true ? String(reason!.dropFirst("searched for ".count)) : nil
            self = .packageNotFound(spec: spec)
        } else if message.hasPrefix("unknown font family: ") {
            let family = message.dropFirst("unknown font family: ".count)
            self = family.isEmpty ? .other : .unknownFont(family: String(family))
        } else {
            self = .other
        }
    }

    /// The text of `message` inside the parentheses that follow `prefix`, if it has them.
    private static func parenthesized(_ message: String, after prefix: String) -> String? {
        let rest = message.dropFirst(prefix.count)
        guard rest.hasPrefix(" ("), rest.hasSuffix(")") else { return nil }
        let inner = rest.dropFirst(2).dropLast()
        return inner.isEmpty ? nil : String(inner)
    }

    /// The actions worth offering, best first. Empty for `.other`.
    var quickActions: [TypstQuickAction] {
        switch self {
        case .missingFile: [.locateFile]
        case .accessDenied: [.locateFile, .allowFolderAccess]
        case .packageNotFound, .packageOffline, .packageDownloadFailed: [.retry]
        case .unknownFont: [.openFontSettings]
        case .other: []
        }
    }
}

nonisolated extension TypstDiagnostic {
    /// What this diagnostic is about. A problem inside a package's own files is `.other`: the user
    /// cannot locate or fix files in a package.
    var kind: TypstDiagnosticKind {
        if let location, !location.isInProject { return .other }
        return TypstDiagnosticKind(message: message)
    }
}
