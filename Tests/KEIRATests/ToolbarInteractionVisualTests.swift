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

    func testSearchMovesPromptlyAndSettlesWithoutReversing() {
        let positions = (0...60).map { ToolbarSearchMotion.easeOut(CGFloat($0) / 60) }
        XCTAssertEqual(positions.first, 0)
        XCTAssertEqual(positions.last, 1)
        XCTAssertGreaterThan(positions[30], 0.7)
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertLessThanOrEqual(ToolbarSearchMotion.duration, 0.18)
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

    @MainActor
    func testAccessoryPressExpandsWithinTheGlassInsetAndRespectsReduceMotion() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("Requires Liquid Glass") }
        let scale = TitlebarAccessoryButtonStyle.pressScale(pressed: true, reduceMotion: false)
        XCTAssertGreaterThan(scale, 1)
        XCTAssertLessThan((scale - 1) * LibraryShellMetrics.unifiedToolbarControlDiameter / 2,
                          ToolbarSearchMotion.pressInset)
        XCTAssertEqual(TitlebarAccessoryButtonStyle.pressScale(pressed: false, reduceMotion: false), 1)
        XCTAssertEqual(TitlebarAccessoryButtonStyle.pressScale(pressed: true, reduceMotion: true), 1)
    }

    func testSearchButtonAndEditorNeverDrawOverEachOther() {
        for step in 0...100 {
            let opacity = ToolbarSearchMotion.searchOpacities(progress: CGFloat(step) / 100)
            XCTAssertEqual(opacity.icon * opacity.field, 0)
        }
        XCTAssertEqual(ToolbarSearchMotion.searchOpacities(progress: 0).icon, 1)
        XCTAssertEqual(ToolbarSearchMotion.searchOpacities(progress: 1).field, 1)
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
