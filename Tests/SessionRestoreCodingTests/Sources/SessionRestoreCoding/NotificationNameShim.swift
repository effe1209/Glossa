import Foundation

// Test-only stand-in: the real name is declared in WindowCloseCoordinator.swift, which
// drags in the window layer. SessionRestoreStore only needs the name to observe it.
extension Notification.Name {
    static let glossaWindowDidFailToEnterFullScreen = Notification.Name("GlossaWindowDidFailToEnterFullScreen")
}
