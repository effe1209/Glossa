// Stand-ins for what MarkdownChrome.swift refers to outside itself. Only the Markdown format
// commands' shortcut text uses them; nothing here is exercised by the tests.
enum ShortcutCatalog {
    static func canonicalID(for id: String) -> String { id }
}

struct ShortcutModel {
    var isNone: Bool { true }
    var displayString: String { "" }
    static func currentForMarkdown(for id: String) -> ShortcutModel { ShortcutModel() }
}
