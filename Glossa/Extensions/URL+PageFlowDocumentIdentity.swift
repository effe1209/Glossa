//
//  URL+PageFlowDocumentIdentity.swift
//  Glossa
//
//  Canonical file URL helpers for document identity comparisons.
//

import Foundation

extension URL {
    var glossaCanonicalDocumentURL: URL {
        guard isFileURL else { return self }
        return standardizedFileURL.resolvingSymlinksInPath()
    }

    /// A security-scoped bookmark for cross-launch reopen (S8 session restore) —
    /// the single minting primitive the restore-capture path uses, matching the
    /// `.withSecurityScope` bookmark `RecentFilesManager` creates. Valid while the
    /// app still has access to the file (an open document, or a user-selected URL).
    /// Returns `nil` for a non-file URL or when the sandbox won't vend a scoped
    /// bookmark (non-sandboxed build / no access) — the caller then falls back to
    /// the plain path.
    var glossaSecurityScopedBookmark: Data? {
        guard isFileURL else { return nil }
        return try? bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    /// The Markdown file extensions PageFlow treats as a Markdown document. The
    /// single authority every Markdown classification composes — the openable-document
    /// gate, the open-path content routing (`TabManager.documentKind`), and the open
    /// panel's allowed types — so the set never drifts between entry points. Add a
    /// new Markdown-family extension (or `.html` later) in exactly one place.
    static let glossaMarkdownExtensions = ["md", "markdown"]

    /// Whether this URL names a Markdown document by extension.
    var glossaIsMarkdown: Bool {
        URL.glossaMarkdownExtensions.contains(pathExtension.lowercased())
    }

    var glossaIsEPUB: Bool {
        pathExtension.lowercased() == "epub"
    }

    /// The file extensions Glossa treats as a Typst source. Like the Markdown set, the
    /// one place the Typst classification starts from.
    static let glossaTypstExtensions = ["typ"]

    /// Whether this URL names a Typst source by extension.
    var glossaIsTypst: Bool {
        URL.glossaTypstExtensions.contains(pathExtension.lowercased())
    }

    /// The file extensions Glossa opens as a document tab: PDF, the Markdown family,
    /// EPUB and Typst. The single authority the OPEN gates (`onOpenURL`,
    /// `application(open:)`, pending-URL enqueue, Recent Files) filter on, so the
    /// set never drifts between entry points. NOT a substitute for the strict
    /// per-engine load firewalls — `PDFManager.loadDocument` stays PDF-only and a
    /// `.md` is still routed exclusively through `MarkdownDocumentManager`.
    /// A folder that can be opened as a Typst project: a directory, and not a package (an app, a bundle) that Finder shows as one file.
    var glossaIsOpenableFolder: Bool {
        guard isFileURL, let values = try? resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else { return false }
        return values.isDirectory == true && values.isPackage != true
    }

    var glossaIsOpenableDocument: Bool {
        pathExtension.lowercased() == "pdf" || glossaIsMarkdown || glossaIsEPUB || glossaIsTypst
    }
}
