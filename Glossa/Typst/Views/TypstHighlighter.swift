//
//  TypstHighlighter.swift
//  Glossa
//
//  Colors the Typst source with the grammar the compiler reads (`TypstSyntax.highlight`). The colors are
//  rendering attributes (see TypstRenderingAttributes.swift): no text, no selection, no layout and no undo
//  step changes, and the buffer never hears of it.
//
//  Incremental: an edit marks its lines dirty and, a frame later (so a burst of keys is one pass), only those
//  lines are recolored: the colors follow the typing instead of waiting for a pause. A full pass follows once
//  typing has settled, but only after an edit that can change the color of text far away (an opened `/*` or `$`,
//  a bracket, a newline...): letters and digits cannot. It is applied in slices so the main thread never holds a
//  frame for long. The parse and the byte→UTF-16
//  conversion run off the main thread, on a snapshot; a result that no longer matches the text is dropped.
//

import AppKit
import TypstCore

/// One colored run of the text, in UTF-16 units of the text view.
struct TypstHighlightRun: Equatable, Sendable {
    let range: NSRange
    let tag: TypstHighlightTag
}

/// What each tag looks like. The colors follow the system appearance, so the editor reads in light and dark.
enum TypstHighlightTheme {
    /// `nil`: the tag stays in the plain text color.
    static func color(for tag: TypstHighlightTag) -> NSColor? { colors[tag] }

    /// The tags that have a color, for tests.
    static var coloredTags: Set<TypstHighlightTag> { Set(colors.keys) }

    private static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor {
        func make(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let lightColor = make(light), darkColor = make(dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        }
    }

    private static let colors: [TypstHighlightTag: NSColor] = [
        // Code: keywords and `#` in purple, functions in blue, values in orange and green.
        .keyword: pair(0x9B2393, 0xFC5FA3),
        .function: pair(0x0F68A0, 0x6BDFFF),
        .interpolated: pair(0x9B2393, 0xFC5FA3),
        .string: pair(0xC41A16, 0xFC6A5D),
        .number: pair(0x1C00CF, 0xD0BF69),
        .operator: pair(0x6C36A9, 0xB4A0F0),
        // Comments recede.
        .comment: pair(0x6A737D, 0x7F8C98),
        // Markup.
        .heading: pair(0x0B4F79, 0x4EB0CC),
        .strong: pair(0x8A4B08, 0xE5B567),
        .emph: pair(0x8A4B08, 0xE5B567),
        .raw: pair(0x836C28, 0xBFA24E),
        .link: pair(0x1B6AC9, 0x5AA2FF),
        .escape: pair(0xB5472F, 0xF0916F),
        .listMarker: pair(0xC25F00, 0xFFA14F),
        .listTerm: pair(0xC25F00, 0xFFA14F),
        // Labels and references.
        .label: pair(0x1C7E6A, 0x4FD0B0),
        .ref: pair(0x1C7E6A, 0x4FD0B0),
        // Math.
        .mathDelimiter: pair(0x007A8A, 0x4CC9DA),
        .mathOperator: pair(0x007A8A, 0x4CC9DA),
        .mathGroupingParens: pair(0x4F8A93, 0x78B5BD),
        // A mistake the parser found.
        .error: pair(0xD1242F, 0xFF6A69),
    ]
}

@MainActor
final class TypstHighlighter {
    private weak var textView: NSTextView?
    /// Bumps on every edit: a result computed for an older value is dropped.
    private var version = 0
    /// The lines changed since the last recolor, in the text's current coordinates.
    private(set) var pending: NSRange?
    /// Results dropped because the text moved on while they were computed.
    private(set) var droppedResults = 0
    /// For tests: runs after a result is computed and before it is checked against the text.
    var beforeApply: (() -> Void)?
    /// For tests: runs after each slice of a full pass is applied.
    var afterSlice: (() -> Void)?
    private var task: Task<Void, Never>?

    /// How long the changed lines wait before they are recolored: about a frame, to join the keys of a burst.
    var quickDelay: Duration = .milliseconds(10)
    /// How long typing must pause before the whole text is recolored (after an edit that needs it).
    var fullDelay: Duration = .milliseconds(250)
    /// An edit since the last full pass could have changed colors beyond its own lines.
    private(set) var needsFullPass = false
    /// Runs applied to the text per main-actor turn in a full pass.
    var sliceSize = 500

    func attach(_ textView: NSTextView) { self.textView = textView }

    /// Whether replacing `removed` with `inserted` can change how text outside the edited lines is read: anything but
    /// letters, digits and blanks can (a delimiter opens or closes a span, a newline ends a paragraph).
    nonisolated static func editIsStructural(removed: String, inserted: String) -> Bool {
        func plain(_ text: String) -> Bool {
            text.unicodeScalars.allSatisfy { $0 == " " || $0 == "\t" || CharacterSet.alphanumerics.contains($0) }
        }
        return !(plain(removed) && plain(inserted))
    }

    /// An edit of the text view: `range` was replaced by `replacementLength` units. `structural`: see `editIsStructural`.
    func noteEdit(range: NSRange, replacementLength: Int, structural: Bool = true) {
        version += 1
        if structural { needsFullPass = true }
        let inserted = NSRange(location: range.location, length: replacementLength)
        let delta = replacementLength - range.length
        if let old = pending {
            var moved = old
            if range.location >= NSMaxRange(old) {
                // After the dirty lines: they stay where they are.
            } else if NSMaxRange(range) <= old.location {
                moved.location += delta
            } else {
                let start = min(old.location, range.location)
                let end = max(NSMaxRange(old), NSMaxRange(range)) + delta
                moved = NSRange(location: start, length: max(0, end - start))
            }
            pending = NSUnionRange(moved, inserted)
        } else {
            pending = inserted
        }
        schedule(quickFirst: true)
    }

    /// The text changed some way the view did not report (undo, redo, a reload): recolor everything.
    func highlightAll() {
        version += 1
        pending = nil
        needsFullPass = true
        schedule(quickFirst: false)
    }

    /// Returns when everything scheduled so far has been applied or dropped.
    func waitUntilIdle() async {
        while let current = task {
            await current.value
            if task == current { break }
        }
    }

    private func schedule(quickFirst: Bool) {
        task?.cancel()
        let quick = quickDelay, full = fullDelay
        task = Task { [weak self] in
            if quickFirst {
                try? await Task.sleep(for: quick)
                guard !Task.isCancelled else { return }
                await self?.recolorDirtyLines()
                guard self?.needsFullPass == true else { return }
                try? await Task.sleep(for: full)
                guard !Task.isCancelled else { return }
            }
            await self?.recolorAll()
        }
    }

    // MARK: Passes

    private func recolorDirtyLines() async {
        guard let textView, let dirty = pending else { return }
        let text = textView.string, ownVersion = version
        let nsText = text as NSString
        guard nsText.length > 0 else { pending = nil; return }
        let clamped = NSIntersectionRange(dirty, NSRange(location: 0, length: nsText.length))
        let location = min(dirty.location, nsText.length)
        let region = nsText.lineRange(for: clamped.length > 0 ? clamped : NSRange(location: min(location, nsText.length - 1), length: 0))
        let runs = await Task.detached(priority: .userInitiated) { Self.runs(in: text, utf16: region) }.value
        beforeApply?()
        guard ownVersion == version, let textView = self.textView else { droppedResults += ownVersion == version ? 0 : 1; return }
        apply(runs, over: region, in: textView)
        pending = nil
    }

    private func recolorAll() async {
        guard let textView else { return }
        let text = textView.string, ownVersion = version
        let length = (text as NSString).length
        let runs = await Task.detached(priority: .userInitiated) { Self.runs(in: text, utf16: nil) }.value
        beforeApply?()
        guard ownVersion == version else { droppedResults += 1; return }
        var start = 0, index = 0
        repeat {
            guard ownVersion == version, let textView = self.textView else { return }
            let end = min(index + sliceSize, runs.count)
            let slice = Array(runs[index..<end])
            let regionEnd = end == runs.count ? length : NSMaxRange(slice[slice.count - 1].range)
            apply(slice, over: NSRange(location: start, length: max(0, regionEnd - start)), in: textView)
            start = regionEnd
            index = end
            afterSlice?()
            if index < runs.count { await Task.yield() }
        } while index < runs.count
        if runs.isEmpty, let textView = self.textView {
            apply([], over: NSRange(location: 0, length: length), in: textView)
        }
        pending = nil
        needsFullPass = false
    }

    private func apply(_ runs: [TypstHighlightRun], over region: NSRange, in textView: NSTextView) {
        let region = NSIntersectionRange(region, textView.fullTextRange)
        guard region.length > 0 else { return }
        textView.removeRenderingAttributes([.foregroundColor], over: region)
        for run in runs {
            guard let color = TypstHighlightTheme.color(for: run.tag) else { continue }
            let range = NSIntersectionRange(run.range, region)
            if range.length > 0 { textView.addRenderingAttributes([.foregroundColor: color], over: range) }
        }
    }

    // MARK: Parsing

    /// The colored runs of `text`, in UTF-16 units: all of it, or only the part in `region`. The text is
    /// parsed whole either way, so a run's tag never depends on where the region starts.
    nonisolated static func runs(in text: String, utf16 region: NSRange?) -> [TypstHighlightRun] {
        let offsets = TextOffsets(text)
        let spans: [TypstHighlightSpan]
        do {
            if let region {
                let bytes = offsets.byteRange(forUTF16: region.location..<NSMaxRange(region))
                    ?? 0..<offsets.byteCount
                spans = try TypstSyntax.highlight(text, bytes: bytes)
            } else {
                spans = try TypstSyntax.highlight(text)
            }
        } catch {
            return []
        }
        return spans.compactMap { span in
            offsets.nsRange(forBytes: span.start..<span.end).map { TypstHighlightRun(range: $0, tag: span.tag) }
        }
    }
}
