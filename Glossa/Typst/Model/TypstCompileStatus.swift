//
//  TypstCompileStatus.swift
//  Glossa
//
//  How the last compilation went, in the one word the toolbar shows. Worked out from what the tab
//  already holds (the preview's state and the diagnostics), so it cannot disagree with them.
//

import Foundation

enum TypstCompileStatus: Equatable {
    /// Nothing has compiled yet.
    case idle
    case compiling
    /// Compiling, and `count` packages are being fetched first.
    case downloading(count: Int)
    /// The preview is current and nothing is wrong.
    case upToDate
    /// The preview is current; `count` warnings.
    case warnings(count: Int)
    /// The newest compilation failed; `count` errors (0 when the result could not be read).
    case failed(errorCount: Int)

    static func make(isCompiling: Bool, downloading: Int = 0, preview: TypstPreviewCoordinator.State,
                     errorCount: Int, warningCount: Int) -> TypstCompileStatus {
        if isCompiling { return downloading > 0 ? .downloading(count: downloading) : .compiling }
        switch preview {
        case .empty:
            return errorCount > 0 ? .failed(errorCount: errorCount) : .idle
        case .failedWithoutPreview(let count), .outdated(let count):
            return .failed(errorCount: max(count, errorCount))
        case .current:
            if errorCount > 0 { return .failed(errorCount: errorCount) }
            return warningCount > 0 ? .warnings(count: warningCount) : .upToDate
        }
    }

    var title: String {
        switch self {
        case .idle: "Not compiled"
        case .compiling: "Compiling…"
        case .downloading(let count): count == 1 ? "Downloading package…" : "Downloading \(count) packages…"
        case .upToDate: "Up to date"
        case .warnings(let count): count == 1 ? "1 warning" : "\(count) warnings"
        case .failed(let count): count == 0 ? "Failed" : (count == 1 ? "1 error" : "\(count) errors")
        }
    }

    var symbol: String {
        switch self {
        case .idle: "circle"
        case .compiling: "arrow.triangle.2.circlepath"
        case .downloading: "arrow.down.circle"
        case .upToDate: "checkmark.circle.fill"
        case .warnings: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }
}

/// How a Typst tab divides its width.
enum TypstTabLayout: CaseIterable, Equatable, Sendable {
    case sourceOnly
    case split
    case previewOnly

    var showsSource: Bool { self != .previewOnly }
    var showsPreview: Bool { self != .sourceOnly }

    var title: String {
        switch self {
        case .sourceOnly: "Source Only"
        case .split: "Source and Preview"
        case .previewOnly: "Preview Only"
        }
    }

    var symbol: String {
        switch self {
        case .sourceOnly: "text.alignleft"
        case .split: "rectangle.split.2x1"
        case .previewOnly: "doc.richtext"
        }
    }
}
