//
//  DocumentKind.swift
//  Glossa
//
//  The tab content a URL opens as, decided by file extension — the single
//  authority the open paths branch on so a `.md` never reaches the PDF firewall.
//

import Foundation

/// `nil` means the extension names no document Glossa opens: callers decide what to
/// do (the open paths report it as a document that won't open), so an unknown file
/// is never assumed to be a PDF. Classified off the shared predicates
/// (`URL.glossaIsMarkdown`, `URL.glossaIsEPUB`, `URL.glossaIsTypst`).
enum DocumentKind: Equatable {
    case pdf
    case markdown
    case epub
    case typst

    init?(url: URL) {
        if url.glossaIsMarkdown { self = .markdown }
        else if url.glossaIsEPUB { self = .epub }
        else if url.glossaIsTypst { self = .typst }
        else if url.pathExtension.lowercased() == "pdf" { self = .pdf }
        else { return nil }
    }
}
