//
//  TypstModels.swift
//  TypstCore
//
//  What the core reports, as plain values. Every position here is a **byte offset into the
//  file's UTF-8 text**, exactly as Typst gives it. Converting to the editor's UTF-16 units and
//  to lines and columns is one job in one place (`TextOffsets`), never done by hand elsewhere.
//

import Foundation

/// A range of bytes in one file.
public struct TypstLocation: Equatable, Hashable, Sendable, Codable {
    /// Path inside the project (or the package), without a leading `/`.
    public let file: String
    /// `@namespace/name:version` when the file belongs to a package; nil for the project's own.
    public let package: String?
    /// Byte offsets into the file's UTF-8 text; `end` is exclusive.
    public let start: Int
    public let end: Int

    /// True when the file is the project's own, so it can be opened and selected in the editor.
    public var isInProject: Bool { package == nil }
}

/// A hint, or one step of the trace (the calls, imports and show rules that led to a problem).
public struct TypstRelated: Equatable, Hashable, Sendable, Codable {
    public let message: String
    public let location: TypstLocation?
}

public struct TypstDiagnostic: Equatable, Hashable, Sendable, Codable {
    public enum Severity: String, Sendable, Codable {
        case error
        case warning
    }

    public let severity: Severity
    public let message: String
    /// Nil for a problem that points into no file.
    public let location: TypstLocation?
    public let hints: [TypstRelated]
    /// Innermost first.
    public let trace: [TypstRelated]

    private enum CodingKeys: String, CodingKey {
        case severity, message, location, hints, trace
    }
}

/// What a compilation produced.
public struct TypstCompileOutput: Sendable {
    /// The number the caller passed to `compile`, so a result that arrives late can be told from a current one.
    public let generation: UInt64
    /// The PDF, or nil when the document has errors.
    public let pdf: Data?
    /// Pages of the PDF, 0 when there is none.
    public let pageCount: Int
    /// Errors first, then warnings.
    public let diagnostics: [TypstDiagnostic]
    /// How long compiling and exporting took.
    public let duration: Duration

    public var hasErrors: Bool { diagnostics.contains { $0.severity == .error } }
}

/// The PDF an export makes: plain PDF, or one that conforms to an archival standard (PDF/A), which Typst checks as it writes.
public enum TypstPDFStandard: UInt32, CaseIterable, Sendable, Equatable {
    case standard = 0
    case pdfA2b = 1
    case pdfA3b = 2
    case pdfA4 = 3

    /// What a menu or panel calls it.
    public var title: String {
        switch self {
        case .standard: "PDF"
        case .pdfA2b: "PDF/A-2b"
        case .pdfA3b: "PDF/A-3b"
        case .pdfA4: "PDF/A-4"
        }
    }

    public var isArchival: Bool { self != .standard }
}

/// A place in the preview. Pages start at 1; points are 1/72 inch from the page's top-left.
public struct TypstPreviewPosition: Equatable, Hashable, Sendable {
    public let page: Int
    public let x: Double
    public let y: Double
}

/// One option the editor can offer while typing.
public struct TypstCompletion: Equatable, Hashable, Sendable, Decodable {
    /// What it completes to; unknown names (from a newer core) are kept as they are.
    public let kind: String
    /// What the list shows.
    public let label: String
    /// What replaces the typed text, possibly with snippet markers like `${name}`; the label when nil.
    public let apply: String?
    /// A short description, at most a sentence.
    public let detail: String?
    /// For a symbol, the character it stands for.
    public let symbol: String?
}

/// The options at a cursor: they replace the text from `fromByteOffset` up to the cursor.
public struct TypstCompletions: Equatable, Sendable {
    public let fromByteOffset: Int
    public let items: [TypstCompletion]
}

/// Where a click in the preview leads.
public enum TypstJump: Equatable, Sendable {
    /// A place in a source file (`package` is nil for the project's own).
    case source(file: String, package: String?, byteOffset: Int)
    /// A link to open.
    case url(String)
    /// Another place in the preview.
    case page(TypstPreviewPosition)
}

/// What kind of thing a run of text is: the key the editor's theme looks colors up by.
/// Unknown names (from a newer core) are kept, not dropped.
public struct TypstHighlightTag: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let comment = TypstHighlightTag(rawValue: "comment")
    public static let punctuation = TypstHighlightTag(rawValue: "punctuation")
    public static let escape = TypstHighlightTag(rawValue: "escape")
    public static let strong = TypstHighlightTag(rawValue: "strong")
    public static let emph = TypstHighlightTag(rawValue: "emph")
    public static let link = TypstHighlightTag(rawValue: "link")
    public static let raw = TypstHighlightTag(rawValue: "raw")
    public static let label = TypstHighlightTag(rawValue: "label")
    public static let ref = TypstHighlightTag(rawValue: "ref")
    public static let heading = TypstHighlightTag(rawValue: "heading")
    public static let listMarker = TypstHighlightTag(rawValue: "list_marker")
    public static let listTerm = TypstHighlightTag(rawValue: "list_term")
    public static let mathDelimiter = TypstHighlightTag(rawValue: "math_delimiter")
    public static let mathOperator = TypstHighlightTag(rawValue: "math_operator")
    public static let mathGroupingParens = TypstHighlightTag(rawValue: "math_grouping_parens")
    public static let keyword = TypstHighlightTag(rawValue: "keyword")
    public static let `operator` = TypstHighlightTag(rawValue: "operator")
    public static let number = TypstHighlightTag(rawValue: "number")
    public static let string = TypstHighlightTag(rawValue: "string")
    public static let function = TypstHighlightTag(rawValue: "function")
    public static let interpolated = TypstHighlightTag(rawValue: "interpolated")
    public static let error = TypstHighlightTag(rawValue: "error")
}

/// A run of bytes `start..<end` of one tag.
public struct TypstHighlightSpan: Equatable, Hashable, Sendable, Codable {
    public let start: Int
    public let end: Int
    public let tag: TypstHighlightTag
}
