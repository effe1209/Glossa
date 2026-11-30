import Foundation

/// Stands in for the EPUB reader's saved state, which `DocumentViewState` carries but these tests do not use.
struct EPUBPersistedReaderState: Codable, Equatable, Sendable {
    var chapterIndex = 0
}
