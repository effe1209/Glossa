//
//  TypstCompletionPopup.swift
//  Glossa
//
//  The list of completions, drawn by hand: a few rows with a letter for the kind, the label, and below the
//  list the description of the chosen option (for a parameter, what it is for). It lives inside the text
//  view, next to the caret, and never takes the keyboard: the text view keeps it and sends it the keys.
//

import AppKit

final class TypstCompletionPopupView: NSView {
    static let rowHeight: CGFloat = 20
    static let detailHeight: CGFloat = 38
    static let width: CGFloat = 320

    private(set) var model: TypstCompletionModel
    /// A row was clicked: the index into the model's items.
    var onPick: ((Int) -> Void)?

    init(model: TypstCompletionModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = false
        shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 10
            s.shadowOffset = NSSize(width: 0, height: -3)
            s.shadowColor = NSColor.black.withAlphaComponent(0.3)
            return s
        }()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    // Clicks on a row are handled here; they must not move the text view's caret.
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The popup sits inside the text view, which asks for the text cursor over its whole area: here the pointer is the
    // arrow, set by a cursor rect and, since the text view also sets its cursor as the mouse moves, by a tracking area.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set() }

    func update(_ model: TypstCompletionModel) {
        self.model = model
        setFrameSize(Self.size(for: model))
        needsDisplay = true
    }

    static func size(for model: TypstCompletionModel) -> NSSize {
        let rows = CGFloat(model.visibleRange.count) * rowHeight + 8
        let detail: CGFloat = model.selectedItem.detail == nil ? 0 : detailHeight
        return NSSize(width: width, height: rows + detail)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let body = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSColor.windowBackgroundColor.setFill()
        body.fill()
        NSColor.separatorColor.setStroke()
        body.lineWidth = 0.5
        body.stroke()

        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for (row, index) in model.visibleRange.enumerated() {
            let item = model.items[index]
            let rect = NSRect(x: 4, y: 4 + CGFloat(row) * Self.rowHeight, width: bounds.width - 8, height: Self.rowHeight)
            let isSelected = index == model.selected
            if isSelected {
                NSColor.selectedContentBackgroundColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
            }
            let primary: NSColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
            let badge = Self.badge(for: item)
            (badge.text as NSString).draw(
                at: NSPoint(x: rect.minX + 8, y: rect.minY + 3),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold),
                                 .foregroundColor: isSelected ? primary : badge.color])
            (item.label as NSString).draw(
                in: NSRect(x: rect.minX + 28, y: rect.minY + 2, width: rect.width - 60, height: rect.height - 3),
                withAttributes: [.font: mono, .foregroundColor: primary,
                                 .paragraphStyle: Self.truncating])
            if let symbol = item.symbol {
                (symbol as NSString).draw(
                    at: NSPoint(x: rect.maxX - 22, y: rect.minY + 2),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: primary])
            }
        }
        if let detail = model.selectedItem.detail {
            let top = 8 + CGFloat(model.visibleRange.count) * Self.rowHeight
            NSColor.separatorColor.setFill()
            NSRect(x: 8, y: top - 3, width: bounds.width - 16, height: 0.5).fill()
            (detail as NSString).draw(
                in: NSRect(x: 12, y: top + 1, width: bounds.width - 24, height: Self.detailHeight - 6),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        }
    }

    private static let truncating: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    /// The letter and color that say what an option is.
    static func badge(for item: TypstCompletionItem) -> (text: String, color: NSColor) {
        switch item.kind {
        case "func": return ("ƒ", .systemPurple)
        case "param": return ("p", .systemOrange)
        case "constant": return ("c", .systemTeal)
        case "type": return ("T", .systemGreen)
        case "syntax": return ("#", .systemPink)
        case "snippet": return ("◆", .systemMint)
        case "symbol": return ("∑", .systemBlue)
        case "label": return ("@", .systemIndigo)
        case "path": return ("/", .systemBrown)
        case "package": return ("▣", .systemBrown)
        case "font": return ("A", .systemGray)
        default: return ("·", .secondaryLabelColor)
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = Int((point.y - 4) / Self.rowHeight)
        let range = model.visibleRange
        guard row >= 0, range.lowerBound + row < range.upperBound else { return }
        onPick?(range.lowerBound + row)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 1 else { return }
        var next = model
        next.move(by: delta > 0 ? -1 : 1)
        update(next)
    }
}
