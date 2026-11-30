import XCTest
@testable import SessionRestoreCoding

final class SessionRestoreCodingTests: XCTestCase {
    private let bookmark = Data([0x00, 0x01, 0x02, 0xFF])

    /// A session as every build saved it before `kind` existed: no `kind`, no `placement`.
    private var legacyJSON: Data {
        Data(#"{"windows":[{"tabs":[{"path":"/tmp/a.pdf","bookmark":"AAEC/w=="},{"path":"/tmp/b.md"}],"activeIndex":1}]}"#.utf8)
    }

    /// Each test gets its own throw-away suite; the real preferences are never read or written.
    private func isolatedDefaults() -> UserDefaults {
        let name = "glossa.tests.sessionrestorecoding." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testASessionSavedBeforeKindExistedDecodesUnchanged() throws {
        let state = try JSONDecoder().decode(SessionRestoreState.self, from: legacyJSON)
        XCTAssertEqual(state.windows.count, 1)
        XCTAssertEqual(state.windows[0].activeIndex, 1)
        XCTAssertEqual(state.windows[0].tabs, [
            RestoreTab(path: "/tmp/a.pdf", bookmark: bookmark),
            RestoreTab(path: "/tmp/b.md", bookmark: nil),
        ])
        XCTAssertTrue(state.windows[0].tabs.allSatisfy { $0.kind == nil })
        XCTAssertNil(state.windows[0].placement)
    }

    func testKindRoundTrips() throws {
        let state = SessionRestoreState(windows: [WindowSessionState(
            tabs: [RestoreTab(path: "/tmp/project", bookmark: bookmark, kind: "typstProject"),
                   RestoreTab(path: "/tmp/a.pdf", bookmark: nil)],
            activeIndex: 0)])
        let decoded = try JSONDecoder().decode(SessionRestoreState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
        XCTAssertEqual(decoded.windows[0].tabs[0].kind, "typstProject")
        XCTAssertNil(decoded.windows[0].tabs[1].kind)
    }

    func testAMissingKindIsNotWrittenSoTheFileStaysWhatItWas() throws {
        let data = try JSONEncoder().encode(RestoreTab(path: "/tmp/a.pdf", bookmark: nil))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["kind"])
        XCTAssertEqual(object["path"] as? String, "/tmp/a.pdf")
    }

    func testAnOlderBuildStillReadsASessionThatHasAKind() throws {
        // The old shape of a tab, as it was before `kind`: unknown keys are ignored.
        struct OldRestoreTab: Codable, Equatable { var path: String; var bookmark: Data? }
        let data = try JSONEncoder().encode(RestoreTab(path: "/tmp/p", bookmark: bookmark, kind: "typstProject"))
        let old = try JSONDecoder().decode(OldRestoreTab.self, from: data)
        XCTAssertEqual(old, OldRestoreTab(path: "/tmp/p", bookmark: bookmark))
    }

    func testUnknownKeysInATabAreIgnored() throws {
        let json = Data(#"{"windows":[{"tabs":[{"path":"/tmp/a.pdf","kind":"future","somethingElse":[1,2]}]}]}"#.utf8)
        let state = try JSONDecoder().decode(SessionRestoreState.self, from: json)
        XCTAssertEqual(state.windows[0].tabs, [RestoreTab(path: "/tmp/a.pdf", bookmark: nil, kind: "future")])
    }

    func testKindTakesPartInEquality() {
        XCTAssertNotEqual(RestoreTab(path: "/a", bookmark: nil), RestoreTab(path: "/a", bookmark: nil, kind: "typstProject"))
        XCTAssertEqual(RestoreTab(path: "/a", bookmark: nil), RestoreTab(path: "/a", bookmark: nil, kind: nil))
    }

    func testCapturingAndFilteringKeepTheKind() {
        let project = RestoreTab(path: "/tmp/project", bookmark: nil, kind: "typstProject")
        let file = RestoreTab(path: "/tmp/a.pdf", bookmark: nil)
        let captured = WindowSessionState.capturing(orderedTabs: [nil, project, file], activeListIndex: 1)
        XCTAssertEqual(captured?.tabs, [project, file])
        XCTAssertEqual(captured?.activeIndex, 0)
        let filtered = captured?.filteringReopenable { $0.path != "/tmp/a.pdf" }
        XCTAssertEqual(filtered?.tabs, [project])
        XCTAssertEqual(filtered?.tabs.first?.kind, "typstProject")
    }

    @MainActor
    func testTheStoreLoadsAnOldSessionAndSavesWithKind() throws {
        let defaults = isolatedDefaults()
        defaults.set(legacyJSON, forKey: "sessionRestore.v1")   // the key is part of the on-disk contract
        let store = SessionRestoreStore(defaults: defaults)
        var state = store.load()
        XCTAssertEqual(state.windows[0].tabs.count, 2)
        XCTAssertNil(state.windows[0].tabs[0].kind)

        state.windows[0].tabs.append(RestoreTab(path: "/tmp/project", bookmark: nil, kind: "typstProject"))
        store.save(state)
        XCTAssertEqual(SessionRestoreStore(defaults: defaults).load(), state)
    }

    @MainActor
    func testACorruptSessionStillLoadsAsEmpty() {
        let defaults = isolatedDefaults()
        defaults.set(Data("not json".utf8), forKey: "sessionRestore.v1")
        XCTAssertTrue(SessionRestoreStore(defaults: defaults).load().isEmpty)
    }
}
