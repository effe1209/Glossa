//
//  TypstSourceTextView.swift
//  Glossa
//
//  The text view of the Typst source. It is a plain `NSTextView` (TextKit 2) with one change: scrolling
//  to the caret is minimal. Left to itself, the view jumped by about half its height when the caret
//  went past the bottom edge (Return on the last visible line), so the text seemed to move and vanish
//  under the reader. Here the view moves only as far as keeps the caret a few lines inside the edge, and
//  not at all when it already is. It helps with editing (indentation, brackets: `TypstAutoEdit`) and draws what decorates the text and must not touch it: the diagnostic
//  underlines and Find's matches, from spans that follow the text as it is edited.
//

import AppKit

/// A range Find's match is drawn behind, in UTF-16 units of the text.
struct TypstMatchSpan: Equatable {
    var range: NSRange
    var isCurrent: Bool
}

final class TypstSourceTextView: NSTextView {
    static var matchColor: NSColor { NSColor.findHighlightColor.withAlphaComponent(0.45) }
    static var currentMatchColor: NSColor { NSColor.systemOrange.withAlphaComponent(0.6) }

    /// Where the diagnostic underlines are drawn (see `TypstDiagnosticUnderlines`).
    var underlineSpans: [TypstUnderlineSpan] = [] {
        didSet { if underlineSpans != oldValue { needsDisplay = true } }
    }
    /// Where Find's matches are drawn (see `TypstSourceEditor+Find.swift`).
    var matchSpans: [TypstMatchSpan] = [] {
        didSet { if matchSpans != oldValue { needsDisplay = true } }
    }

    /// The two brackets that belong together, softly marked: the pair under the mouse, else the one beside the caret.
    private(set) var bracketSpans: [NSRange] = [] {
        didSet { if bracketSpans != oldValue { needsDisplay = true } }
    }
    private var hoveredBracket: Int?

    /// The bracket under the mouse (nil when none): its pair is marked instead of the caret's.
    func hover(bracketAt index: Int?) {
        hoveredBracket = index
        refreshBracketMatch()
    }

    static var bracketColor: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.35) }

    /// Recomputes the marked pair from the mouse and the caret; called when either or the text changes.
    func refreshBracketMatch() {
        let text = string as NSString
        let found = hoveredBracket.flatMap { TypstBracketMatch.pair(in: text, at: $0) }
            ?? TypstBracketMatch.pair(in: text, caret: selectedRange())
        bracketSpans = found.map { [$0.0, $0.1] } ?? []
    }

    override func didChangeText() {
        super.didChangeText()
        refreshBracketMatch()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?["typstBrackets"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: ["typstBrackets": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let nearest = characterIndexForInsertion(at: point)
        let text = string as NSString
        hoveredBracket = [nearest, nearest - 1].first { index in
            guard index >= 0, index < text.length, TypstBracketMatch.pair(in: text, at: index) != nil,
                  let rect = Self.rect(of: NSRange(location: index, length: 1), in: self) else { return false }
            return rect.contains(point)
        }
        hover(bracketAt: hoveredBracket)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hover(bracketAt: nil)
    }

    private func drawBrackets(in dirtyRect: NSRect) {
        guard !bracketSpans.isEmpty, let layout = textLayoutManager, let content = layout.textContentManager else { return }
        let origin = textContainerOrigin
        Self.bracketColor.setFill()
        for range in bracketSpans {
            guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length),
                  let textRange = NSTextRange(location: start, end: end) else { continue }
            layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                if rect.intersects(dirtyRect) { NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 1), xRadius: 2, yRadius: 2).fill() }
                return true
            }
        }
    }

    /// `range` was replaced by `replacementLength` units: the spans follow their text. What is left of a span
    /// the edit cut into stays; what was inserted is not part of any.
    func noteEdit(range: NSRange, replacementLength: Int) {
        if var session = snippetSession {
            if session.noteEdit(range: range, replacementLength: replacementLength) { snippetSession = session } else { snippetSession = nil }
        }
        if !underlineSpans.isEmpty {
            underlineSpans = Self.remap(underlineSpans, edited: range, replacementLength: replacementLength,
                                        range: { $0.range }) { span, new in TypstUnderlineSpan(range: new, isError: span.isError) }
        }
        if !matchSpans.isEmpty {
            matchSpans = Self.remap(matchSpans, edited: range, replacementLength: replacementLength,
                                    range: { $0.range }) { span, new in TypstMatchSpan(range: new, isCurrent: span.isCurrent) }
        }
    }

    static func remap<Span>(_ spans: [Span], edited: NSRange, replacementLength: Int,
                            range: (Span) -> NSRange, make: (Span, NSRange) -> Span) -> [Span] {
        let delta = replacementLength - edited.length
        var result: [Span] = []
        for span in spans {
            let r = range(span)
            let start = r.location, end = NSMaxRange(r)
            if end <= edited.location {
                result.append(span)
            } else if start >= NSMaxRange(edited) {
                result.append(make(span, NSRange(location: start + delta, length: r.length)))
            } else {
                if start < edited.location {
                    result.append(make(span, NSRange(location: start, length: edited.location - start)))
                }
                if end > NSMaxRange(edited) {
                    result.append(make(span, NSRange(location: edited.location + replacementLength, length: end - NSMaxRange(edited))))
                }
            }
        }
        return result
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawMatches(in: rect)
        drawBrackets(in: rect)
        drawPlaceholders(in: rect)
    }

    /// The placeholders still to fill in, softly marked behind the text; the one selected is already marked by the selection.
    private func drawPlaceholders(in dirtyRect: NSRect) {
        guard let session = snippetSession, let layout = textLayoutManager, let content = layout.textContentManager else { return }
        let origin = textContainerOrigin
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        for (i, range) in session.placeholders.enumerated() where i != session.index {
            guard let start = content.location(content.documentRange.location, offsetBy: range.location) else { continue }
            if range.length == 0 {
                // An empty place for the caret: a thin bar the height of the line.
                layout.enumerateTextSegments(in: NSTextRange(location: start), type: .standard, options: []) { _, frame, _, _ in
                    let bar = NSRect(x: frame.minX + origin.x - 1, y: frame.minY + origin.y + 1, width: 3, height: max(0, frame.height - 2))
                    if bar.intersects(dirtyRect) { NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill() }
                    return false
                }
                continue
            }
            guard let end = content.location(start, offsetBy: range.length), let textRange = NSTextRange(location: start, end: end) else { continue }
            layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                if rect.intersects(dirtyRect) { NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 1), xRadius: 3, yRadius: 3).fill() }
                return true
            }
        }
    }

    private func drawMatches(in dirtyRect: NSRect) {
        guard !matchSpans.isEmpty, let layout = textLayoutManager, let content = layout.textContentManager else { return }
        let origin = textContainerOrigin
        for current in [false, true] {
            (current ? Self.currentMatchColor : Self.matchColor).setFill()
            for span in matchSpans where span.isCurrent == current {
                guard let start = content.location(content.documentRange.location, offsetBy: span.range.location),
                      let end = content.location(start, offsetBy: span.range.length),
                      let textRange = NSTextRange(location: start, end: end) else { continue }
                layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                    let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                    if rect.intersects(dirtyRect) { NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: 1), xRadius: 2, yRadius: 2).fill() }
                    return true
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawUnderlines(in: dirtyRect)
    }

    /// Where the numbers end, from the view's left edge: the text starts further in.
    static let gutterNumbersTrailing: CGFloat = 36

    private var gutter: TypstLineNumberGutter?

    /// The strip of line numbers over the left margin: a view of its own, because the text itself is drawn by
    /// views above this one's `draw`.
    private func installGutter() {
        guard gutter == nil else { return }
        let view = TypstLineNumberGutter(textView: self)
        addSubview(view)
        gutter = view
        postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: self, queue: .main) { [weak self] _ in
            self?.layoutGutter()
        }
        NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: self, queue: .main) { [weak self] _ in
            self?.gutter?.needsDisplay = true
        }
        layoutGutter()
    }

    private func layoutGutter() {
        gutter?.frame = NSRect(x: 0, y: 0, width: textContainerOrigin.x, height: bounds.height)
        gutter?.needsDisplay = true
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview != nil { installGutter() }
    }

    private func drawUnderlines(in dirtyRect: NSRect) {
        guard !underlineSpans.isEmpty, let layout = textLayoutManager, let content = layout.textContentManager else { return }
        let origin = textContainerOrigin
        for span in underlineSpans {
            guard let start = content.location(content.documentRange.location, offsetBy: span.range.location),
                  let end = content.location(start, offsetBy: span.range.length),
                  let textRange = NSTextRange(location: start, end: end) else { continue }
            let path = NSBezierPath()
            path.lineWidth = 1.3
            path.setLineDash([1.6, 2.2], count: 2, phase: 0)
            path.lineCapStyle = .round
            layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                if rect.intersects(dirtyRect.insetBy(dx: -2, dy: -4)) {
                    path.move(to: NSPoint(x: rect.minX, y: rect.maxY - 1.5))
                    path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - 1.5))
                }
                return true
            }
            guard !path.isEmpty else { continue }
            TypstDiagnosticUnderlines.color(isError: span.isError).setStroke()
            path.stroke()
        }
    }

    /// How many lines of context stay between the caret and the edge it scrolled towards.
    static let contextLines: CGFloat = 3

    // MARK: Snippets (see TypstSnippetSession)

    /// The placeholders of the snippet just inserted, while Tab walks through them.
    private(set) var snippetSession: TypstSnippetSession? {
        didSet { if snippetSession != oldValue { needsDisplay = true } }
    }
    /// True while a Tab moves the selection by itself: that is not the reader leaving the snippet.
    private var isWalkingSnippet = false

    /// Replaces `range` with a snippet's text, as one undo step, and selects its first placeholder; Tab then walks
    /// through the others. Without placeholders the caret goes to the end of the text.
    func insertSnippet(text: String, placeholders: [NSRange], replacing range: NSRange) {
        snippetSession = nil
        let first = placeholders.first.map { NSRange(location: range.location + $0.location, length: $0.length) }
            ?? NSRange(location: range.location + (text as NSString).length, length: 0)
        apply(TypstAutoEdit.Edit(range: range, text: text, selection: first))
        let absolute = placeholders.map { NSRange(location: range.location + $0.location, length: $0.length) }
        snippetSession = TypstSnippetSession(span: NSRange(location: range.location, length: (text as NSString).length),
                                             placeholders: absolute)
    }

    /// Inserts a catalog snippet at the selection: on the line's indentation, a block on lines of its own, the
    /// selected text in the snippet's slot for it. One undo step; Tab then walks the placeholders left.
    func insertSnippet(_ snippet: TypstSnippet) {
        guard isEditable else { return }
        let plan = TypstSnippetInsertion.plan(for: snippet, in: string as NSString, selection: selectedRange())
        insertSnippet(text: plan.text, placeholders: plan.placeholders, replacing: plan.range)
        window?.makeFirstResponder(self)
    }

    /// Inserts a catalog snippet in place of `word` (what was typed to ask for it): planned as if the word were not
    /// there, so a block does not see it as text on its line, and written over it in one undo step.
    func insertSnippet(_ snippet: TypstSnippet, replacingWord word: NSRange) {
        guard isEditable, NSMaxRange(word) <= (string as NSString).length else { return }
        let without = (string as NSString).replacingCharacters(in: word, with: "") as NSString
        let plan = TypstSnippetInsertion.plan(for: snippet, in: without, selection: NSRange(location: word.location, length: 0))
        insertSnippet(text: plan.text, placeholders: plan.placeholders, replacing: word)
    }

    /// Ends the walk through the placeholders; the text stays as it is.
    func endSnippet() { snippetSession = nil }

    /// The selection changed: leaving the snippet ends the walk, and clicking into another placeholder moves it there.
    func snippetSelectionChanged() {
        guard var session = snippetSession, !isWalkingSnippet else { return }
        let selection = selectedRange()
        guard session.allows(selection: selection) else { snippetSession = nil; return }
        session.follow(selection: selection)
        snippetSession = session
    }

    private func walkSnippet(_ move: TypstSnippetSession.Move) {
        isWalkingSnippet = true
        defer { isWalkingSnippet = false }
        switch move {
        case .select(let range):
            setSelectedRange(range)
            scrollRangeToVisible(range)
        case .finish(let caret):
            snippetSession = nil
            setSelectedRange(caret)
            scrollRangeToVisible(caret)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        guard var session = snippetSession else {
            if canHelp, let edit = TypstAutoEdit.outdent(in: string as NSString, selection: selectedRange()) { apply(edit); return }
            super.insertBacktab(sender)
            return
        }
        let range = session.previous()
        snippetSession = session
        walkSnippet(.select(range))
    }

    /// Typing over a placeholder that is selected replaces it: the editing help (a bracket wrapping the
    /// selection) is for text the reader selected, not for one the snippet did.
    private var selectionIsPlaceholder: Bool {
        guard let session = snippetSession else { return false }
        let selection = selectedRange()
        return selection.length > 0 && selection == session.current
    }

    // MARK: Completion (see TypstCompletionCoordinator)

    /// Set by the editor when the tab can offer completions.
    var completion: TypstCompletionCoordinator?
    /// Offered every paste first: returns true when it took it (a picture), false to paste as usual.
    var pasteImage: ((NSPasteboard) -> Bool)?


    override func moveUp(_ sender: Any?) {
        if completion?.move(by: -1) == true { return }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        if completion?.move(by: 1) == true { return }
        super.moveDown(sender)
    }

    override func insertTab(_ sender: Any?) {
        if completion?.accept() == true { return }
        guard var session = snippetSession else {
            // Tab over several lines indents them all; anywhere else it types a tab.
            if canHelp, let edit = TypstAutoEdit.indent(in: string as NSString, selection: selectedRange()) { apply(edit); return }
            super.insertTab(sender)
            return
        }
        let move = session.next()
        snippetSession = session
        walkSnippet(move)
    }

    override func cancelOperation(_ sender: Any?) {
        if completion?.isActive == true { completion?.dismiss(); return }
        if snippetSession != nil { snippetSession = nil; return }
        super.cancelOperation(sender)
    }

    /// ⌥Esc and F5: complete now, even where typing alone would not offer it.
    override func complete(_ sender: Any?) {
        guard let completion else { super.complete(sender); return }
        completion.requestExplicitly()
    }

    override func mouseDown(with event: NSEvent) {
        completion?.dismiss()
        super.mouseDown(with: event)
    }

    /// Told when this view takes the keyboard: with two columns, the one the reader works in becomes the active one.
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        completion?.dismiss()
        return super.resignFirstResponder()
    }

    // MARK: Editing help (see TypstAutoEdit)

    /// Applies an edit as one undo step, through the usual change notifications.
    private func apply(_ edit: TypstAutoEdit.Edit) {
        guard shouldChangeText(in: edit.range, replacementString: edit.text), let storage = textStorage else { return }
        storage.replaceCharacters(in: edit.range, with: edit.text)
        setSelectedRange(edit.selection)
        didChangeText()
        scrollRangeToVisible(selectedRange())
    }

    private var canHelp: Bool { isEditable && !hasMarkedText() }

    override func insertNewline(_ sender: Any?) {
        if completion?.accept() == true { return }
        guard canHelp else { super.insertNewline(sender); return }
        let text = string as NSString
        let selection = selectedRange()
        apply(TypstListContinuation.newline(in: text, selection: selection)
              ?? TypstAutoEdit.newline(in: text, selection: selection))
    }

    /// A text view reads only text from the pasteboard, so Paste (menu and Command-V) stays dimmed for a picture on its
    /// own. With the picture hook set, picture formats count as readable too; the hook decides what to do with them.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        let types = super.readablePasteboardTypes
        guard pasteImage != nil else { return types }
        return types + [.png, .tiff].filter { !types.contains($0) }
    }

    override func paste(_ sender: Any?) {
        if let pasteImage, pasteImage(.general) { return }
        super.paste(sender)
    }

    // MARK: Dropping pictures

    /// Whether a drag carries pictures this view takes (see `TypstPasteboardImage`) rather than leaving them to the text view,
    /// which would type the path of each file.
    private func carriesPictures(_ sender: NSDraggingInfo) -> Bool {
        isEditable && pasteImage != nil && TypstPasteboardImage.content(in: sender.draggingPasteboard) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        carriesPictures(sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        carriesPictures(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        carriesPictures(sender) ? true : super.prepareForDragOperation(sender)
    }

    /// Pictures dropped on the source go in where they were dropped: the caret moves to the drop point and they are brought in
    /// as a paste would (copied into `assets`, `#image` inserted there).
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard carriesPictures(sender), let pasteImage else { return super.performDragOperation(sender) }
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        let length = (string as NSString).length
        setSelectedRange(NSRange(location: min(index, length), length: 0))
        window?.makeFirstResponder(self)
        return pasteImage(sender.draggingPasteboard)
    }

    override func deleteBackward(_ sender: Any?) {
        guard canHelp, let edit = TypstAutoEdit.backspace(in: string as NSString, selection: selectedRange()) else {
            super.deleteBackward(sender)
            return
        }
        apply(edit)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        // Only a character typed at the caret (AppKit passes no range for it); a paste, an input method and
        // a programmatic insertion with a range are left alone.
        let typed = (insertString as? String) ?? (insertString as? NSAttributedString)?.string
        if canHelp, !selectionIsPlaceholder, replacementRange.location == NSNotFound, let typed, typed.count == 1, let character = typed.first,
           let edit = TypstAutoEdit.typing(character, in: string as NSString, selection: selectedRange()) {
            apply(edit)
            return
        }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        guard let scrollView = enclosingScrollView, let target = Self.rect(of: range, in: self) else {
            super.scrollRangeToVisible(range)
            return
        }
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let visibleTop = clip.bounds.minY + insets.top
        let visibleBottom = clip.bounds.maxY - insets.bottom
        let origin = Self.minimalOriginY(target: target, visibleTop: visibleTop, visibleBottom: visibleBottom,
                                         currentOriginY: clip.bounds.origin.y, contextLines: Self.contextLines)
        guard abs(origin - clip.bounds.origin.y) > 0.5 else { return }
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: origin))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The vertical origin the clip view must have for `target` to sit inside the visible band with
    /// `contextLines` of margin, moving as little as possible; the current origin if it already does.
    /// A target taller than the band is aligned to its top.
    static func minimalOriginY(target: NSRect, visibleTop: CGFloat, visibleBottom: CGFloat,
                               currentOriginY: CGFloat, contextLines: CGFloat) -> CGFloat {
        let height = visibleBottom - visibleTop
        let margin = min(target.height * contextLines, max(0, (height - target.height) / 2))
        if target.height + 2 * margin > height { return currentOriginY + (target.minY - margin - visibleTop) }
        if target.minY < visibleTop + margin { return currentOriginY + (target.minY - margin - visibleTop) }
        if target.maxY > visibleBottom - margin { return currentOriginY + (target.maxY + margin - visibleBottom) }
        return currentOriginY
    }

    /// The rect of `range` in the view's coordinates: its text segments, or for a caret the line it sits on.
    static func rect(of range: NSRange, in textView: NSTextView) -> NSRect? {
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: range.location) else { return nil }
        let end = content.location(start, offsetBy: range.length) ?? start
        layout.ensureLayout(for: NSTextRange(location: start))
        var union: NSRect?
        if range.length > 0, let textRange = NSTextRange(location: start, end: end) {
            layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
                union = union.map { $0.union(frame) } ?? frame
                return true
            }
        }
        if union == nil, let fragment = layout.textLayoutFragment(for: start) {
            // A caret: the line it sits on, which also covers an empty line and a wrapped paragraph's later lines.
            let frame = fragment.layoutFragmentFrame
            let offset = content.offset(from: fragment.rangeInElement.location, to: start)
            let line = fragment.textLineFragments.last { $0.characterRange.location <= offset } ?? fragment.textLineFragments.first
            union = line.map {
                NSRect(x: frame.minX + $0.typographicBounds.minX, y: frame.minY + $0.typographicBounds.minY,
                       width: max(1, $0.typographicBounds.width), height: $0.typographicBounds.height)
            } ?? frame
        }
        guard var rect = union else { return nil }
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        return rect
    }
}


/// The muted line numbers in the left margin of the Typst source: one per line of the text, at the first row of a
/// wrapped line.
final class TypstLineNumberGutter: NSView {
    private weak var textView: NSTextView?

    init(textView: NSTextView) {
        self.textView = textView
        super.init(frame: .zero)
        autoresizingMask = [.height]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let textView, let layout = textView.textLayoutManager, let content = layout.textContentManager else { return }
        let text = textView.string as NSString
        let starts = TypstLineNumbers.lineStarts(in: text)
        let font = NSFont.monospacedDigitSystemFont(ofSize: max(10, (textView.font?.pointSize ?? 13) - 2), weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
        let origin = textView.textContainerOrigin
        // From the first fragment on screen only: walking from the top would lay the whole text out.
        let from = layout.textLayoutFragment(for: NSPoint(x: origin.x, y: max(0, dirtyRect.minY - origin.y)))?.rangeInElement.location
            ?? layout.documentRange.location
        func draw(_ number: Int, top: CGFloat, height: CGFloat) {
            let label = String(number) as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: TypstSourceTextView.gutterNumbersTrailing - size.width, y: top + (height - size.height) / 2),
                       withAttributes: attributes)
            lastDrawn = number
        }
        var lastDrawn = 0
        var endY = origin.y, endHeight = font.boundingRectForFont.height, reachedEnd = true
        layout.enumerateTextLayoutFragments(from: from, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.maxY + origin.y < dirtyRect.minY { return true }
            if frame.minY + origin.y > dirtyRect.maxY { reachedEnd = false; return false }
            // Not the fragment of the empty last line, if the layout makes one: that one is what is placed below.
            if !fragment.rangeInElement.isEmpty {
                // The layout may already hold the empty last line as the last row of this fragment.
                if let last = fragment.textLineFragments.last, last.characterRange.length == 0, fragment.textLineFragments.count > 1 {
                    endY = frame.minY + last.typographicBounds.minY + origin.y
                    endHeight = last.typographicBounds.height
                } else {
                    endY = frame.maxY + origin.y
                    endHeight = fragment.textLineFragments.last?.typographicBounds.height ?? endHeight
                }
            }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            let first = fragment.textLineFragments.first
            draw(TypstLineNumbers.number(at: offset, starts: starts),
                 top: frame.minY + (first?.typographicBounds.minY ?? 0) + origin.y, height: first?.typographicBounds.height ?? frame.height)
            return true
        }
        // The empty last line (after a final newline, or an empty text) has no fragment to walk: it sits right under the last one.
        if reachedEnd, lastDrawn < starts.count, starts.last == text.length, endY <= dirtyRect.maxY, endY + endHeight >= dirtyRect.minY {
            draw(starts.count, top: endY, height: endHeight)
        }
    }
}
