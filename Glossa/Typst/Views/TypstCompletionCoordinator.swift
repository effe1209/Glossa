//
//  TypstCompletionCoordinator.swift
//  Glossa
//
//  Completion in the Typst source, from the keyboard side: typing asks the provider (after a short pause,
//  and only the newest question counts), the answer becomes a popup next to the caret, and the text view
//  sends it the keys (↑/↓ choose, Tab or Return accept, Esc closes). Typing never waits for any of it: the
//  provider runs in a task that a newer keystroke cancels. Accepting is one undo step.
//

import AppKit

@MainActor
final class TypstCompletionCoordinator {
    /// How long typing pauses before the provider is asked.
    static let debounce: Duration = .milliseconds(120)

    private weak var textView: TypstSourceTextView?
    private let provider: TypstCompletionProvider
    private let debounce: Duration
    private var task: Task<Void, Never>?
    private var generation = 0
    private var popup: TypstCompletionPopupView?
    /// What the text and caret were when the popup was shown: a move without an edit closes it.
    private var shownText = ""
    private var shownCaret = 0
    /// True while an accepted option is being written: that edit must not ask again.
    private var isApplying = false

    init(textView: TypstSourceTextView, provider: @escaping TypstCompletionProvider,
         debounce: Duration = TypstCompletionCoordinator.debounce) {
        self.textView = textView
        self.provider = provider
        self.debounce = debounce
    }

    var isActive: Bool { popup != nil }
    var model: TypstCompletionModel? { popup?.model }

    // MARK: Asking

    /// The text changed by typing or deleting: ask again (or close) once typing pauses.
    func textChanged() {
        guard !isApplying else { return }
        guard let textView, textView.selectedRange().length == 0,
              TypstCompletionModel.isTrigger(textView.string as NSString, caret: textView.selectedRange().location) else {
            dismiss()
            return
        }
        request(explicit: false, after: debounce)
    }

    /// Asked for with a key: at once, and even where typing alone would not.
    func requestExplicitly() { request(explicit: true, after: .zero) }

    private func request(explicit: Bool, after delay: Duration) {
        guard let textView, textView.isEditable, !textView.hasMarkedText() else { return }
        task?.cancel()
        generation += 1
        let mine = generation
        let text = textView.string
        let caret = textView.selectedRange().location
        let provider = provider
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
            }
            let core = await provider(text, caret, explicit)
            if Task.isCancelled { return }
            // The catalog's snippets go in front of what the core offers.
            let result = TypstSnippetCompletions.merged(core: core, text: text, caret: caret, explicit: explicit)
            self?.received(result, generation: mine, text: text, caret: caret)
        }
    }

    private func received(_ result: TypstCompletionResult?, generation: Int, text: String, caret: Int) {
        // A newer question, a different text or a moved caret make this answer stale.
        guard generation == self.generation, let textView, textView.string == text,
              textView.selectedRange() == NSRange(location: caret, length: 0),
              let result, let model = TypstCompletionModel(result, keeping: popup?.model.selectedItem.label) else {
            if generation == self.generation { dismiss() }
            return
        }
        shownText = text
        shownCaret = caret
        show(model, in: textView)
    }

    // MARK: Showing

    private func show(_ model: TypstCompletionModel, in textView: TypstSourceTextView) {
        let view: TypstCompletionPopupView
        if let popup {
            view = popup
            view.update(model)
        } else {
            view = TypstCompletionPopupView(model: model)
            view.onPick = { [weak self] index in
                self?.pick(index)
            }
            view.update(model)
            textView.addSubview(view)
            popup = view
        }
        view.setFrameOrigin(origin(for: view.frame.size, from: model.from, in: textView))
    }

    /// Below the line the replaced text starts on, or above it where there is no room below.
    private func origin(for size: NSSize, from: Int, in textView: NSTextView) -> NSPoint {
        let length = (textView.string as NSString).length
        let location = min(max(0, from), length)
        var caretRect = NSRect(x: textView.textContainerInset.width, y: textView.textContainerInset.height, width: 1, height: 16)
        if let window = textView.window {
            let screen = textView.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
            if screen != .zero {
                caretRect = textView.convert(window.convertFromScreen(screen), from: nil)
            }
        }
        let visible = textView.visibleRect
        var x = min(caretRect.minX, max(visible.minX, visible.maxX - size.width - 8))
        x = max(visible.minX + 4, x)
        var y = caretRect.maxY + 2
        if y + size.height > visible.maxY { y = max(visible.minY + 2, caretRect.minY - size.height - 2) }
        return NSPoint(x: x, y: y)
    }

    func dismiss() {
        task?.cancel()
        task = nil
        generation += 1
        popup?.removeFromSuperview()
        popup = nil
    }

    // MARK: Keys

    /// Moves the choice. Returns false (the key is not ours) when no popup is open.
    @discardableResult
    func move(by delta: Int) -> Bool {
        guard let popup else { return false }
        var next = popup.model
        next.move(by: delta)
        popup.update(next)
        if let textView { popup.setFrameOrigin(origin(for: popup.frame.size, from: next.from, in: textView)) }
        return true
    }

    /// Writes the chosen option. Returns false when no popup is open.
    @discardableResult
    func accept() -> Bool {
        guard let popup, let textView else { return false }
        let model = popup.model
        let caret = textView.selectedRange().location
        let item = model.selectedItem
        dismiss()
        isApplying = true
        if let id = item.snippetID, let snippet = TypstSnippets.snippet(withID: id) {
            // A catalog snippet: it lands as from the Insert menu (indentation, a block on its own lines) in place of
            // the word that asked for it.
            textView.insertSnippet(snippet, replacingWord: NSRange(location: min(model.from, caret), length: caret - min(model.from, caret)))
        } else {
            let insertion = TypstCompletionModel.insertion(accepting: item, from: model.from, caret: caret)
            textView.insertSnippet(text: insertion.text, placeholders: insertion.placeholders, replacing: insertion.range)
        }
        isApplying = false
        // A folder of a path was chosen: go on into it.
        if item.kind == "path", item.insertion.hasSuffix("/") { requestExplicitly() }
        return true
    }

    private func pick(_ index: Int) {
        guard var model = popup?.model else { return }
        model.choose(index)
        popup?.update(model)
        accept()
    }

    /// The caret moved or the selection changed. Without an edit, that ends the popup.
    func selectionChanged() {
        guard popup != nil, let textView else { return }
        let selection = textView.selectedRange()
        if textView.string == shownText, selection != NSRange(location: shownCaret, length: 0) { dismiss() }
        else if selection.length > 0 { dismiss() }
    }
}
