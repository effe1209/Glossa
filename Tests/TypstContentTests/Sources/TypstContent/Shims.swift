import AppKit
import Observation

// Stand-ins for the app types TypstContent.swift refers to. Only what it uses; the real ones are in
// TabSession.swift, TabManager.swift and TabDocument.swift (a test compares the protocol).

struct UndoAvailability: Equatable {
    var canUndo = false
    var canRedo = false
    init() {}
    init(_ manager: UndoManager) { canUndo = manager.canUndo; canRedo = manager.canRedo }
}

@MainActor
@Observable
final class UndoAvailabilityMirror {
    @ObservationIgnored let manager = UndoManager()
    var availability: UndoAvailability { UndoAvailability(manager) }
}

final class TabSession {}

@MainActor
final class TabManager {
    private(set) var toasts: [String] = []
    func postTransientToast(_ message: String, duration: TimeInterval = 2) { toasts.append(message) }
}

@MainActor
struct QuitSaveContext {
    let session: TabSession
    let owner: () -> TabManager?
    let reveal: () -> Void
}

/// The requirements of the app's TabDocument, copied. `TabDocumentContractTests` fails if the real
/// protocol's members differ from `TabDocumentShim.members`.
@MainActor
protocol TabDocument: AnyObject {
    var undoManager: UndoManager { get }
    var undoAvailability: UndoAvailability { get }
    var restoreBookmark: Data? { get }
    var hasContent: Bool { get }
    var canReplaceWithoutPrompt: Bool { get }
    var canSave: Bool { get }
    var canSaveAs: Bool { get }
    var isDirty: Bool { get }
    var documentTitle: String { get }
    var needsSaveAs: Bool { get }
    @discardableResult func saveSync() -> Bool
    func saveAsSync(to url: URL, isSecurityScoped: Bool) -> Bool
    func finishPendingWrites()
    func finishPendingWritesInBackground() async
    var hasPendingWrites: Bool { get }
    func saveForQuitInBackground(context: QuitSaveContext, whileApproved: @escaping () -> Bool) async -> Bool
    func ownsAnnotationResponder(_ responder: NSResponder?) -> Bool
    func cleanup()
    func captureViewSnapshot()
    func restoreViewSnapshot()
    func clearSearchSnapshot()
}

enum TabDocumentShim {
    static let members: Set<String> = [
        "undoManager", "undoAvailability", "restoreBookmark", "hasContent", "canReplaceWithoutPrompt", "canSave",
        "canSaveAs", "isDirty", "documentTitle", "needsSaveAs", "saveSync", "saveAsSync", "finishPendingWrites",
        "finishPendingWritesInBackground", "hasPendingWrites", "saveForQuitInBackground", "ownsAnnotationResponder",
        "cleanup", "captureViewSnapshot", "restoreViewSnapshot", "clearSearchSnapshot",
    ]
}
