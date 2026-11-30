import AppKit
import PDFKit

// Stand-ins for the app types the PDF view mentions; none is exercised by these tests.
enum InteractionMode { case select, pan }

final class AnnotationManager {
    enum StickyMarkup { case highlight, underline }
}

enum DesignTokens {
    static let viewerBackground = NSColor.windowBackgroundColor
    static let pdfDefaultScale: CGFloat = 1
    static let pdfMinScale: CGFloat = 0.1
    static let pdfMaxScale: CGFloat = 8
}

struct ShortcutModel {
    var nsKeyEquivalent: String { "" }
    var nsModifierFlags: NSEvent.ModifierFlags { [] }
    static func current(for action: String) -> ShortcutModel { ShortcutModel() }
}

struct ColorPreset { let name: String; let color: NSColor }

final class SettingsManager {
    static let shared = SettingsManager()
    var highlightPresets: [ColorPreset] { [] }
    var underlinePresets: [ColorPreset] { [] }
    var commentPresets: [ColorPreset] { [] }
}

enum CommentTextView {
    static func owns(_ responder: NSResponder?, owner: AnyObject) -> Bool { false }
}
