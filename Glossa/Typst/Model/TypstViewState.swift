//
//  TypstViewState.swift
//  Glossa
//
//  Where the reader was in a Typst document: the cursor in the source, the place in the preview and its
//  zoom, and how the tab divided its width. Kept per file (`DocumentStateStore`), so reopening the file,
//  or relaunching, lands back there.
//

import Foundation

struct TypstViewState: Equatable {
    /// The cursor, as an offset in the source's UTF-16 units.
    var cursorOffset: Int?
    /// The page of the preview at the top of the view (0-based) and the point on it, in page space.
    var previewPage: Int?
    var previewPoint: CGPoint?
    var previewScale: CGFloat?
    /// Whether the preview was fitting the pane's width, rather than at the reader's own zoom.
    var previewIsAutoScaling: Bool?
    /// `TypstTabLayout`, by name.
    var layout: String?

    var isEmpty: Bool {
        cursorOffset == nil && previewPage == nil && previewPoint == nil && previewScale == nil
            && previewIsAutoScaling == nil && layout == nil
    }
}

extension TypstTabLayout {
    var stateName: String {
        switch self {
        case .sourceOnly: "sourceOnly"
        case .split: "split"
        case .previewOnly: "previewOnly"
        }
    }

    /// The layout a saved name stands for, nil for one this build does not know.
    init?(stateName: String) {
        guard let match = Self.allCases.first(where: { $0.stateName == stateName }) else { return nil }
        self = match
    }
}
