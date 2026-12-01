import XCTest
@testable import ToolbarFold

final class ToolbarFoldTests: XCTestCase {
    private func fold(pinned: Bool = false, peeking: Bool = false, tabs: CGFloat = 200, strip: CGFloat = 600,
                      slot: CGFloat = 36, open: CGFloat = 535) -> ToolbarFold {
        ToolbarFold(isPinned: pinned, isPeeking: peeking, tabsWidth: tabs, tabStripWidth: strip, slotWidth: slot, openWidth: open)
    }

    // MARK: The peek zone is the sphere

    func testFoldedTheToolbarOpensOnlyOverTheSphere() {
        XCTAssertEqual(fold().peekReach, 36)
    }

    func testTheEmptyRoomBesideTheTabsDoesNotOpenIt() {
        // Plenty of free strip beside a single tab: the zone used to cover it, so the toolbar opened over the tab.
        XCTAssertEqual(fold(tabs: 120, strip: 900).peekReach, 36)
        XCTAssertEqual(fold(tabs: 120, strip: 300).peekReach, 36)
    }

    func testTabsFillingTheStripDoNotChangeIt() {
        XCTAssertEqual(fold(tabs: 600, strip: 600).peekReach, 36)
        XCTAssertEqual(fold(tabs: 900, strip: 600).peekReach, 36, "tabs that do not fit")
    }

    func testOpenThePointerCanTravelOverTheWholeToolbar() {
        XCTAssertEqual(fold(peeking: true).peekReach, 535)
        XCTAssertEqual(fold(pinned: true, tabs: 100, strip: 900, open: 535).peekReach, 535, "pinned and holding its width")
    }

    func testAPinnedToolbarCrowdedOutStaysAsSmallAsTheSphereUntilItPeeks() {
        let crowded = fold(pinned: true, tabs: 700, strip: 600)
        XCTAssertFalse(crowded.holdsWidth)
        XCTAssertEqual(crowded.peekReach, 36)
    }

    func testAZeroWidthToolbarCannotShrinkTheZoneBelowTheSphere() {
        XCTAssertEqual(fold(peeking: true, open: 10).peekReach, 36)
    }

    // MARK: What the zone's change leaves alone

    func testFoldingAndOverhangRulesAreUnchanged() {
        let floating = fold(peeking: true, tabs: 200, strip: 300, open: 535)
        XCTAssertTrue(floating.isFloating)
        XCTAssertEqual(floating.overhang, 499)
        XCTAssertEqual(floating.coveredStripWidth, 300)
        XCTAssertTrue(floating.coversTabSwitcher)
        XCTAssertTrue(fold(pinned: true, tabs: 100, strip: 900).holdsWidth)
        XCTAssertFalse(fold(pinned: true, tabs: 880, strip: 600).holdsWidth)
    }
}
