//
//  TypstSyntax.swift
//  TypstCore
//
//  Syntax highlighting from Typst's own parser: the editor colors text with the grammar the
//  compiler reads. It needs no engine and no project.
//

import Foundation
import GlossaTypstCore

public enum TypstSyntax {
    /// The highlighted runs of `text`, in order and never overlapping. Text with no tag (plain
    /// words, spaces) has no span. Offsets are bytes of the UTF-8 text.
    public static func highlight(_ text: String) throws -> [TypstHighlightSpan] {
        let reply = try take(withUTF8(text) { gt_highlight($0, $1) })
        return try decode(SpansReply.self, from: reply).spans
    }

    /// Like `highlight(_:)`, only the spans in the byte range, cut to it. The whole text is
    /// parsed (a tag depends on what surrounds it) but only that part is returned, so the editor
    /// can color just what changed.
    public static func highlight(_ text: String, bytes range: Range<Int>) throws -> [TypstHighlightSpan] {
        guard range.lowerBound >= 0 else { return try highlight(text, bytes: 0..<max(0, range.upperBound)) }
        let reply = try take(withUTF8(text) { gt_highlight_range($0, $1, UInt(range.lowerBound), UInt(range.upperBound)) })
        return try decode(SpansReply.self, from: reply).spans
    }
}
