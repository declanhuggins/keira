import AppKit
import SwiftUI
import XCTest
@testable import KEIRA

final class ToolbarInteractionVisualTests: XCTestCase {
    @MainActor
    func testToolbarCountUsesIntrinsicWidthBeforeCompressing() {
        let count = "1,234,567 on Steam + 104 translated matches"
        let title = LibraryToolbarTitle(title: "Discover", subtitle: count)
        let label = NSHostingView(rootView: Text(count).font(.caption).fixedSize())
        let wide = NSHostingView(rootView: title.fixedSize())
        XCTAssertGreaterThanOrEqual(wide.fittingSize.width, label.fittingSize.width)
        let narrow = NSHostingView(rootView: title.frame(width: 116))
        XCTAssertEqual(narrow.fittingSize.height, wide.fittingSize.height, accuracy: 1)
    }

    func testSearchArtworkFollowsActualAccessoryWidthInBothDirections() {
        for width: CGFloat in [36, 64, 138, 213, 240, 162, 52, 36] {
            let progress = ToolbarSearchMotion.progress(width: width)
            XCTAssertEqual(ToolbarSearchMotion.width(progress), width, accuracy: 0.01)
        }
        XCTAssertEqual(ToolbarSearchMotion.progress(width: 0), 0)
        XCTAssertEqual(ToolbarSearchMotion.progress(width: 138), 0.5)
        XCTAssertEqual(ToolbarSearchMotion.progress(width: 300), 1)
    }

    func testHoverDoesNotMoveOrResizeTheToolbarControl() {
        XCTAssertEqual(
            KEIRAToolbarInteractionVisuals.scale(
                isHovered: true,
                isPressed: false,
                isEnabled: true,
                reduceMotion: false
            ),
            1
        )
    }

    func testEnabledToolbarControlCompressesWhenPressed() {
        XCTAssertEqual(
            KEIRAToolbarInteractionVisuals.scale(
                isHovered: true,
                isPressed: true,
                isEnabled: true,
                reduceMotion: false
            ),
            KEIRAToolbarInteractionVisuals.pressedScale
        )
    }

    func testReduceMotionAndDisabledStatesDoNotScale() {
        XCTAssertEqual(
            KEIRAToolbarInteractionVisuals.scale(
                isHovered: true,
                isPressed: false,
                isEnabled: true,
                reduceMotion: true
            ),
            1
        )
        XCTAssertEqual(
            KEIRAToolbarInteractionVisuals.scale(
                isHovered: true,
                isPressed: true,
                isEnabled: false,
                reduceMotion: false
            ),
            1
        )
    }

    func testToolbarTintOnlyAppearsForEnabledHoveredButtons() {
        let tint = KEIRAToolbarInteractionVisuals.highlightOpacity
        XCTAssertGreaterThan(tint(true, true), 0)
        XCTAssertEqual(tint(false, true), 0)
        XCTAssertEqual(tint(true, false), 0)
        XCTAssertEqual(tint(false, false), 0)
    }
}
