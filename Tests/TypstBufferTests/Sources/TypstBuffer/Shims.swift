import Foundation
import Observation

/// Stands in for the app's undo mirror (TabSession.swift), which `TypstBuffer` owns but never reads.
@MainActor
@Observable
final class UndoAvailabilityMirror {
    @ObservationIgnored let manager = UndoManager()
}
