//
//  TypstFindDriver.swift
//  Glossa
//
//  The Typst half of the shared Find surface: the same bar the PDF and Markdown tabs show, driving the
//  source of a Typst tab. It finds the query in the buffer's text (case-insensitive, literal, UTF-16
//  ranges, emoji included) and hands the ranges to whatever shows the source (`TypstFindTarget`), which
//  highlights them, scrolls to the focused one and does the replacing as a single undo step.
//
//  It owns no view: the editor attaches itself as the target when it is made and detaches when it goes,
//  so a tab whose source is hidden still answers Find (with nothing to show). Searching runs off the main
//  thread over a snapshot, and a result for text that has changed since is thrown away.
//

import Foundation
import Observation

/// What shows the source for Find.
@MainActor
protocol TypstFindTarget: AnyObject {
    /// Highlights every range and marks `current` (an index into `ranges`); scrolls to it when asked.
    func showFindMatches(_ ranges: [NSRange], current: Int?, scrollToCurrent: Bool)
    func clearFindMatches()
    /// Replaces every range with `string` as one undo step named `actionName`. False if it could not.
    func replaceFindMatches(_ ranges: [NSRange], with string: String, actionName: String) -> Bool
}

@Observable
@MainActor
final class TypstFindDriver: FindReplacing {
    var searchQuery = ""
    var replacementText = ""
    var showsReplacement = false

    /// The matches, in document order, for `searchedSource`.
    private(set) var results: [NSRange] = []
    /// The focused match's index; 0 when there are none.
    private(set) var currentIndex = 0

    @ObservationIgnored private weak var target: (any TypstFindTarget)?
    @ObservationIgnored private let textProvider: () -> String
    @ObservationIgnored private var searchedSource: String?
    /// Read by `isSearching`, so the bar redraws when a search finishes.
    private var searchedQuery: String?
    @ObservationIgnored private var pendingSearch: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    /// How long typing in the query waits before searching.
    @ObservationIgnored var queryDelay: Duration = .milliseconds(80)
    /// How long typing in the source waits before the matches are found again.
    @ObservationIgnored var sourceDelay: Duration = .milliseconds(200)

    init(textProvider: @escaping () -> String) {
        self.textProvider = textProvider
    }

    // MARK: Target

    /// The editor that shows the source. It gets the highlights again if a search is open.
    func attach(_ target: any TypstFindTarget) {
        // Another column took over: the one before stops showing matches, and the search runs on the new text.
        let handedOver = self.target != nil && self.target !== target
        if handedOver { self.target?.clearFindMatches() }
        self.target = target
        if handedOver { sourceChanged() }
        guard hasResults, searchedSource == textProvider() else { return }
        target.showFindMatches(results, current: currentIndex, scrollToCurrent: false)
    }

    func isAttached(to target: any TypstFindTarget) -> Bool { self.target === target }

    func detach(_ target: any TypstFindTarget) {
        if self.target === target { self.target = nil }
    }

    // MARK: Matching (pure)

    /// Case-insensitive, nonoverlapping UTF-16 occurrences of `query` in `text`.
    nonisolated static func matchRanges(of query: String, in text: String) -> [NSRange] {
        guard !query.isEmpty else { return [] }
        let haystack = text as NSString
        var ranges: [NSRange] = []
        var start = 0
        while start < haystack.length {
            guard !Task.isCancelled else { return [] }
            let found = haystack.range(of: query, options: .caseInsensitive,
                                       range: NSRange(location: start, length: haystack.length - start))
            guard found.location != NSNotFound else { break }
            ranges.append(found)
            start = found.location + max(found.length, 1)
        }
        return ranges
    }

    // MARK: FindDriving

    var query: String { searchQuery }

    func setQuery(_ query: String) { searchQuery = query }

    var isSearching: Bool { !searchQuery.isEmpty && searchedQuery != searchQuery }
    var resultCount: Int { isSearching || searchQuery.isEmpty ? 0 : results.count }
    var currentMatch: Int { hasResults ? currentIndex + 1 : 0 }

    var currentMatchText: String? {
        guard hasResults, let source = searchedSource as NSString?, results.indices.contains(currentIndex),
              NSMaxRange(results[currentIndex]) <= source.length else { return nil }
        return source.substring(with: results[currentIndex])
    }

    func runSearch() {
        cancelPending()
        guard !searchQuery.isEmpty else { clear(); return }
        refresh()
        show(scroll: true)
    }

    /// Query typing never scans on the main actor: bursts coalesce, a stale scan is dropped, and a query
    /// already answered over this text keeps its matches and the reader's place in them.
    func scheduleSearch() {
        if pendingSearch == nil, !searchQuery.isEmpty, searchedQuery == searchQuery, searchedSource == textProvider() { return }
        cancelPending()
        searchedQuery = nil
        let hadResults = !results.isEmpty
        results = []
        currentIndex = 0
        if hadResults { target?.clearFindMatches() }
        guard !searchQuery.isEmpty else { searchedSource = nil; return }
        let mine = generation, query = searchQuery, delay = queryDelay
        pendingSearch = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.generation == mine else { return }
            let source = self.textProvider()
            let found = await Task.detached(priority: .userInitiated) { Self.matchRanges(of: query, in: source) }.value
            guard !Task.isCancelled, self.generation == mine, self.searchQuery == query else { return }
            self.pendingSearch = nil
            guard source == self.textProvider() else { self.scheduleSearch(); return }
            self.results = found
            self.currentIndex = 0
            self.searchedSource = source
            self.searchedQuery = query
            self.show(scroll: true)
        }
    }

    func next() { step(by: 1) }
    func previous() { step(by: -1) }

    private func step(by delta: Int) {
        cancelPending()
        guard !searchQuery.isEmpty else { return }
        if !refreshIfNeeded(), hasResults {
            currentIndex = (currentIndex + delta + results.count) % results.count
        }
        show(scroll: true)
    }

    func clear() {
        cancelPending()
        searchQuery = ""
        results = []
        currentIndex = 0
        searchedSource = nil
        searchedQuery = nil
        target?.clearFindMatches()
    }

    // MARK: FindReplacing

    func setReplacement(_ replacement: String) { replacementText = replacement }
    func setShowingReplacement(_ showing: Bool) { showsReplacement = showing }

    /// Replaces the focused match and moves on to the next one after the inserted text.
    @discardableResult
    func replaceCurrent() -> Bool {
        cancelPending()
        guard !searchQuery.isEmpty, let target else { return false }
        refreshIfNeeded()
        guard hasResults else { show(scroll: false); return false }
        let range = results[currentIndex]
        guard target.replaceFindMatches([range], with: replacementText, actionName: "Replace") else { return false }
        let resume = range.location + (replacementText as NSString).length
        refresh()
        currentIndex = results.firstIndex { $0.location >= resume } ?? 0
        show(scroll: true)
        return true
    }

    /// Replaces every match found now, as one undo step.
    @discardableResult
    func replaceAll() -> Int {
        cancelPending()
        guard !searchQuery.isEmpty, let target else { return 0 }
        refreshIfNeeded()
        guard hasResults else { show(scroll: false); return 0 }
        let count = results.count
        guard target.replaceFindMatches(results, with: replacementText, actionName: "Replace All") else { return 0 }
        refresh()
        show(scroll: false)
        return count
    }

    // MARK: Source changes

    /// The source was edited: the matches are found again a moment later, without moving the reader.
    func sourceChanged() {
        guard !searchQuery.isEmpty, searchedQuery == searchQuery else { return }
        let delay = sourceDelay
        cancelPending()
        let mine = generation
        pendingSearch = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.generation == mine else { return }
            self.pendingSearch = nil
            let previous = self.results.indices.contains(self.currentIndex) ? self.results[self.currentIndex].location : 0
            self.refresh()
            self.currentIndex = self.results.firstIndex { $0.location >= previous } ?? 0
            self.show(scroll: false)
        }
    }

    // MARK: Internals

    private func cancelPending() {
        generation &+= 1
        pendingSearch?.cancel()
        pendingSearch = nil
    }

    private func refresh() {
        let source = textProvider()
        results = Self.matchRanges(of: searchQuery, in: source)
        currentIndex = 0
        searchedSource = source
        searchedQuery = searchQuery
    }

    /// Searches again if the text or the query changed since the last search. True if it did.
    @discardableResult
    private func refreshIfNeeded() -> Bool {
        guard searchedSource != textProvider() || searchedQuery != searchQuery else { return false }
        refresh()
        return true
    }

    private func show(scroll: Bool) {
        guard hasResults else { target?.clearFindMatches(); return }
        target?.showFindMatches(results, current: currentIndex, scrollToCurrent: scroll)
    }
}
