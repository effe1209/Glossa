//
//  TypstSourceEditor.swift
//  Glossa
//
//  The source pane of a Typst tab: a plain `NSTextView` (TextKit 2, from
//  `TypstSourceTextView`) in a monospaced font, editing a `TypstBuffer`. Its undo is the
//  buffer's own `UndoManager`, so the Edit menu and the text view can never drive two stacks.
//  Highlighting (`TypstHighlighter`) and diagnostic underlines (`TypstDiagnosticUnderlines`) are on it;
//  indentation and Find build on it later (M4).
//
//  Evolved from the Markdown split view's source editor, which stays untouched. Reveal requests
//  reuse `SourceLineReveal`.
//

import AppKit
import SwiftUI

/// A request to select a range of the source (UTF-16 units); a new `token` asks again for the same one.
struct TypstSelectionRequest: Equatable {
    var range: Range<Int>?
    var token: Int
}

/// The AppKit half of the editor, kept free of SwiftUI so it can be driven in tests.
@MainActor
final class TypstSourceEditorController: NSObject, NSTextViewDelegate {
    let buffer: TypstBuffer
    private(set) weak var textView: NSTextView?
    private var lastRevealToken = 0
    private var lastSelectionToken = 0
    private let undoObservers = ObserverBag()
    let highlighter = TypstHighlighter()
    let underlines = TypstDiagnosticUnderlines()
    /// Find's backend for this tab, when the tab has one. Set before the view is made.
    var find: TypstFindDriver?
    /// Where menus insert snippets; this editor fills it while it is on screen. Set before the view is made.
    var snippetPort: TypstSnippetPort?
    /// What offers completions while typing, when the tab has one. Set before the view is made.
    var completionProvider: TypstCompletionProvider?
    /// Takes a paste that holds pictures. Set before the view is made.
    var pasteImage: ((NSPasteboard) -> Bool)?
    /// Told when the reader goes into this editor (the other column, if any, stops being the active one).
    var onFocus: (() -> Void)?
    private var lastFocusToken = 0
    /// The buffer's text as this editor last saw it, to tell an undo that the view made from one that changed the buffer itself
    /// (as the update of paths after a move does).
    private var knownBufferText: String

    init(buffer: TypstBuffer) {
        self.buffer = buffer
        knownBufferText = buffer.text
        super.init()
        // Undo and Redo rewrite the text without always reaching `textDidChange`, so the buffer
        // follows the manager itself: whatever the route, it holds what the view shows.
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            undoObservers.add(NotificationCenter.default.addObserver(
                forName: name, object: buffer.undo.manager, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.followUndo()
                    self?.highlighter.highlightAll()
                    self?.underlines.clear()
                    self?.find?.sourceChanged()
                    (self?.textView as? TypstSourceTextView)?.completion?.dismiss()
                    (self?.textView as? TypstSourceTextView)?.endSnippet()
                }
            })
        }
    }

    func makeScrollView() -> NSScrollView {
        // What `NSTextView.scrollableTextView()` builds, with the text view our own, so that scrolling to the
        // caret is minimal.
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        let contentSize = scrollView.contentSize
        let made = TypstSourceTextView(usingTextLayoutManager: true)
        made.minSize = NSSize(width: 0, height: contentSize.height)
        made.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        made.isVerticallyResizable = true
        made.isHorizontallyResizable = false
        made.autoresizingMask = [.width]
        made.textContainer?.containerSize = NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        made.textContainer?.widthTracksTextView = true
        scrollView.documentView = made
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.hasVerticalScroller = true
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isRichText = false
        textView.allowsUndo = true
        // Source code: no typographic substitutions, no spelling or text-replacement rewriting.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        // The left margin holds the line numbers (see `TypstSourceTextView.drawLineNumbers`).
        textView.textContainerInset = NSSize(width: 18 + TypstSourceTextView.gutterNumbersTrailing + 6, height: 12)
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .labelColor
        textView.string = buffer.text
        // After the text is set: that resets the selection, which must not count as the cursor moving.
        textView.delegate = self
        self.textView = textView
        highlighter.attach(textView)
        highlighter.highlightAll()
        if let source = textView as? TypstSourceTextView {
            underlines.attach(source)
            if let completionProvider { source.completion = TypstCompletionCoordinator(textView: source, provider: completionProvider) }
        }
        if let source = textView as? TypstSourceTextView {
            source.pasteImage = pasteImage
            source.onFocus = { [weak self] in
                self?.claimTargets()
                self?.onFocus?()
            }
        }
        return scrollView
    }

    /// Find and the menus' snippet port work on this editor from now on.
    func claimTargets() {
        guard let source = textView as? TypstSourceTextView else { return }
        if find?.isAttached(to: self) != true { find?.attach(self) }
        if let snippetPort, !snippetPort.isClaimed(by: self) {
            snippetPort.claim(by: self) { [weak source] snippet in source?.insertSnippet(snippet) }
        }
    }

    /// Brings the view up to date with the buffer and the chrome around it. `isActive`: this is the column the reader works
    /// in; a request (reveal, selection, keyboard) addressed to the active column is only noted by the other one.
    func update(_ scrollView: NSScrollView, text: String, fontSize: CGFloat, topInset: CGFloat,
                appearanceName: NSAppearance.Name?, reveal: SourceLineReveal,
                selection: TypstSelectionRequest = TypstSelectionRequest(range: nil, token: 0),
                underlines underlineSet: TypstUnderlineSet = .empty, focusToken: Int = 0, isActive: Bool = true) {
        guard let textView else { return }
        if isActive { claimTargets() }
        scrollView.appearance = appearanceName.flatMap { NSAppearance(named: $0) }
        scrollView.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        let font = NSFont.monospacedSystemFont(ofSize: max(11, fontSize - 1), weight: .regular)
        if textView.font != font {
            textView.font = font
            highlighter.highlightAll()
        }
        // An outside change (a reload) reaches the view; the view's own edits already match.
        let reloaded = textView.string != text
        if reloaded {
            let selection = textView.selectedRange()
            textView.string = text
            knownBufferText = buffer.text
            textView.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
            highlighter.highlightAll()
            (textView as? TypstSourceTextView)?.completion?.dismiss()
            (textView as? TypstSourceTextView)?.endSnippet()
        }
        // A reload leaves the stored ranges meaningless; the next result brings new ones.
        if reloaded {
            underlines.discard(through: underlineSet.generation)
            find?.sourceChanged()
        } else {
            underlines.apply(underlineSet)
        }
        if focusToken != lastFocusToken {
            lastFocusToken = focusToken
            if isActive { textView.window?.makeFirstResponder(textView) }
        }
        if reveal.token != lastRevealToken {
            lastRevealToken = reveal.token
            if isActive { self.reveal(line: reveal.line, in: scrollView) }
        }
        if selection.token != lastSelectionToken {
            lastSelectionToken = selection.token
            if isActive, let range = selection.range { select(range, in: scrollView) }
        }
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        syncBufferFromView()
        find?.sourceChanged()
        (textView as? TypstSourceTextView)?.completion?.textChanged()
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        let length = (replacementString as NSString?)?.length ?? 0
        (textView as? TypstSourceTextView)?.noteEdit(range: affectedCharRange, replacementLength: length)
        let removed = affectedCharRange.length > 0 ? (textView.string as NSString).substring(with: affectedCharRange) : ""
        highlighter.noteEdit(range: affectedCharRange, replacementLength: length,
                             structural: TypstHighlighter.editIsStructural(removed: removed, inserted: replacementString ?? ""))
        return true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let textView else { return }
        buffer.cursorOffset = textView.selectedRange().location
        (textView as? TypstSourceTextView)?.completion?.selectionChanged()
        (textView as? TypstSourceTextView)?.snippetSelectionChanged()
        (textView as? TypstSourceTextView)?.refreshBracketMatch()
    }

    private func syncBufferFromView() {
        guard let textView else { return }
        buffer.replaceText(textView.string)
        knownBufferText = buffer.text
    }

    /// After an Undo or Redo: the buffer follows the view, unless the undone step changed the buffer itself, in which case the
    /// view follows the buffer.
    private func followUndo() {
        guard let textView else { return }
        if buffer.text != knownBufferText {
            knownBufferText = buffer.text
            if textView.string != buffer.text {
                let selection = textView.selectedRange()
                textView.string = buffer.text
                textView.setSelectedRange(NSRange(location: min(selection.location, (buffer.text as NSString).length), length: 0))
            }
        } else {
            syncBufferFromView()
        }
    }

    /// The buffer's own manager: Undo and Redo from any route reach the same stack.
    func undoManager(for view: NSTextView) -> UndoManager? { buffer.undo.manager }

    // MARK: Reveal

    /// Zero-based `line` made the selection, centred in the view, and flashed.
    func reveal(line: Int, in scrollView: NSScrollView) {
        guard let textView else { return }
        let string = textView.string as NSString
        var location = 0
        for _ in 0..<max(0, line) {
            guard location < string.length else { break }
            location = NSMaxRange(string.lineRange(for: NSRange(location: location, length: 0)))
        }
        location = min(location, max(0, string.length - 1))
        let range = string.length == 0
            ? NSRange(location: 0, length: 0)
            : string.lineRange(for: NSRange(location: location, length: 0))
        textView.setSelectedRange(NSRange(location: range.location, length: 0))
        center(range, in: scrollView)
        if range.length > 0 { textView.showFindIndicator(for: range) }
    }

    /// Selects `range` (UTF-16 units, clamped to the text), centres it and flashes it. An empty range
    /// puts the cursor there.
    func select(_ range: Range<Int>, in scrollView: NSScrollView) {
        guard let textView else { return }
        let length = (textView.string as NSString).length
        let start = min(max(0, range.lowerBound), length)
        let end = min(max(start, range.upperBound), length)
        let target = NSRange(location: start, length: end - start)
        textView.setSelectedRange(target)
        center(target, in: scrollView)
        if target.length > 0 { textView.showFindIndicator(for: target) }
    }

    func center(_ range: NSRange, in scrollView: NSScrollView) {
        guard let textView else { return }
        if let midY = lineMidY(of: range, in: textView) {
            let visible = scrollView.contentView.bounds.height
            let y = max(0, midY + textView.textContainerInset.height - visible / 2)
            scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: y - scrollView.contentInsets.top))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            textView.scrollRangeToVisible(range)
        }
    }

    /// The vertical middle of a line's layout, read through TextKit 2 so the view stays on it.
    private func lineMidY(of range: NSRange, in textView: NSTextView) -> CGFloat? {
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: range.location) else { return nil }
        layout.ensureLayout(for: NSTextRange(location: start))
        return layout.textLayoutFragment(for: start)?.layoutFragmentFrame.midY
    }
}

/// `text` is the buffer's text as the parent view read it, so a change to the buffer re-runs the
/// parent's body and reaches this view. The controller is made for one buffer: the parent mounts
/// the editor with an identity tied to its tab's content.
/// Removes its observers when the controller goes away, from any thread.
private final class ObserverBag: @unchecked Sendable {
    private var tokens: [NSObjectProtocol] = []
    func add(_ token: NSObjectProtocol) { tokens.append(token) }
    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

struct TypstSourceEditor: NSViewRepresentable {
    let buffer: TypstBuffer
    let text: String
    let fontSize: CGFloat
    let topInset: CGFloat
    let appearanceName: NSAppearance.Name?
    let reveal: SourceLineReveal
    var selection = TypstSelectionRequest(range: nil, token: 0)
    var underlines = TypstUnderlineSet.empty
    /// Find's backend and a counter that asks the editor to take the keyboard (as Find closes).
    var find: TypstFindDriver?
    var focusToken = 0
    /// Offers completions while typing; nil leaves the editor without them.
    var completions: TypstCompletionProvider?
    /// Where menus insert snippets; the editor fills it while it is on screen.
    var snippetPort: TypstSnippetPort?
    /// Takes a paste that holds pictures (see `TypstContent.pasteImage`).
    var pasteImage: ((NSPasteboard) -> Bool)?
    /// Whether this is the column the reader works in (always, with one column), and what to do when the reader goes into it.
    var isActive = true
    var onFocus: (() -> Void)?

    func makeCoordinator() -> TypstSourceEditorController { TypstSourceEditorController(buffer: buffer) }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.find = find
        context.coordinator.completionProvider = completions
        context.coordinator.snippetPort = snippetPort
        context.coordinator.pasteImage = pasteImage
        context.coordinator.onFocus = onFocus
        return context.coordinator.makeScrollView()
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: TypstSourceEditorController) {
        coordinator.find?.detach(coordinator)
        coordinator.snippetPort?.release(by: coordinator)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onFocus = onFocus
        context.coordinator.update(scrollView, text: text, fontSize: fontSize, topInset: topInset,
                                   appearanceName: appearanceName, reveal: reveal, selection: selection,
                                   underlines: underlines, focusToken: focusToken, isActive: isActive)
    }
}
