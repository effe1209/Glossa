import Foundation
import Observation

/// Stands in for the app's undo mirror (TabSession.swift).
@MainActor
@Observable
final class UndoAvailabilityMirror {
    @ObservationIgnored let manager = UndoManager()
}

/// A copy of the reveal request in MarkdownSplitView.swift.
struct SourceLineReveal: Equatable {
    var line: Int
    var token: Int
}
