import Foundation
import XCTest
@testable import DocumentViewState

@MainActor
final class TypstViewStatePersistenceTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var folder: URL!

    override func setUpWithError() throws {
        suite = "glossa-viewstate-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data().write(to: url)
        return url
    }

    private var sample: TypstViewState {
        TypstViewState(cursorOffset: 120, previewPage: 3, previewPoint: CGPoint(x: 12.5, y: 480),
                       previewScale: 1.25, previewIsAutoScaling: false, layout: "previewOnly")
    }

    func testTheStateRoundTripsThroughTheStore() throws {
        let url = try file("paper.typ")
        let store = DocumentStateStore(defaults: defaults)
        store.save(.typst(sample), for: url)
        XCTAssertEqual(store.state(for: url)?.typstViewState, sample)
    }

    func testItSurvivesARelaunch() throws {
        let url = try file("paper.typ")
        DocumentStateStore(defaults: defaults).save(.typst(sample), for: url)
        let reopened = DocumentStateStore(defaults: defaults)
        XCTAssertEqual(reopened.state(for: url)?.typstViewState, sample)
    }

    func testEachFileHasItsOwnState() throws {
        let a = try file("a.typ"), b = try file("b.typ")
        let store = DocumentStateStore(defaults: defaults)
        store.save(.typst(sample), for: a)
        var other = sample
        other.cursorOffset = 7
        store.save(.typst(other), for: b)
        XCTAssertEqual(store.state(for: a)?.typstViewState?.cursorOffset, 120)
        XCTAssertEqual(store.state(for: b)?.typstViewState?.cursorOffset, 7)
    }

    func testANewSaveReplacesTheFieldsWholesale() throws {
        let url = try file("paper.typ")
        let store = DocumentStateStore(defaults: defaults)
        store.save(.typst(sample), for: url)
        store.save(.typst(TypstViewState(cursorOffset: 5)), for: url)
        XCTAssertEqual(store.state(for: url)?.typstViewState, TypstViewState(cursorOffset: 5), "a field now unknown is gone")
    }

    func testAFieldLeftOutIsNotRememberedAsZero() throws {
        let url = try file("paper.typ")
        let store = DocumentStateStore(defaults: defaults)
        store.save(.typst(TypstViewState(layout: "split")), for: url)
        let state = try XCTUnwrap(store.state(for: url)?.typstViewState)
        XCTAssertNil(state.cursorOffset)
        XCTAssertNil(state.previewPage)
        XCTAssertEqual(state.layout, "split")
    }

    func testAnOtherKindOfRecordSaysNothingAboutTypst() throws {
        let url = try file("doc.pdf")
        let store = DocumentStateStore(defaults: defaults)
        store.save(.markdown(anchorOffset: 10, offsetInViewport: 2), for: url)
        XCTAssertNil(store.state(for: url)?.typstViewState)
        XCTAssertEqual(store.state(for: url)?.markdownAnchorOffset, 10)
    }

    func testTheTypstFieldsAreAmongTheKeysAWriteReplaces() {
        for key in ["typstCursorOffset", "typstPreviewPage", "typstPreviewPoint", "typstPreviewScale",
                    "typstPreviewIsAutoScaling", "typstLayout"] {
            XCTAssertTrue(DocumentViewState.knownKeys.contains(key), key)
        }
    }

    func testARecordWrittenBeforeTheFieldsExistedStillDecodes() throws {
        let old = #"{"pageIndex":2,"scaleFactor":1.5,"isAutoScaling":false}"#
        let state = try JSONDecoder().decode(DocumentViewState.self, from: Data(old.utf8))
        XCTAssertEqual(state.pageIndex, 2)
        XCTAssertNil(state.typstViewState)
    }

    func testAKeyANewerBuildAddedSurvivesATypstSave() throws {
        let url = try file("paper.typ")
        // A record as a newer build wrote it: the Typst fields plus one this build does not know.
        let key = url.glossaCanonicalDocumentURL.path
        let record: [String: Any] = [
            "state": ["pageIndex": 0, "scaleFactor": 1, "isAutoScaling": false, "typstCursorOffset": 9, "fromTheFuture": "keep me"],
            "updatedAt": Date().timeIntervalSinceReferenceDate,
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: [key: record]), forKey: DocumentStateStore.storageKey)
        let store = DocumentStateStore(defaults: defaults)
        XCTAssertEqual(store.state(for: url)?.typstViewState?.cursorOffset, 9)
        store.save(.typst(sample), for: url)
        let raw = try XCTUnwrap(defaults.data(forKey: DocumentStateStore.storageKey))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: [String: Any]])
        let state = try XCTUnwrap(object[key]?["state"] as? [String: Any])
        XCTAssertEqual(state["fromTheFuture"] as? String, "keep me")
        XCTAssertEqual(state["typstCursorOffset"] as? Int, 120)
    }
}
