//
//  TypstRuntime.swift
//  Glossa
//
//  The view-layer projection of a Typst tab: the stable tab id plus the live
//  `TypstContent` the editor and preview will bind to. Peer of `MarkdownRuntime`
//  and `EPUBRuntime`. Its `ContentCommands` conformance arrives with the menu
//  commands (T3.15).
//

import Foundation

struct TypstRuntime: Identifiable {
    let tabID: UUID
    let content: TypstContent
    var id: UUID { tabID }
}
