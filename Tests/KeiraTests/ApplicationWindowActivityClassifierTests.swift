import CoreGraphics
import XCTest
@testable import Keira

final class ApplicationWindowActivityClassifierTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1_920, height: 1_080)

    func testVisibleRegularWindowAndFloatingPanelCount() {
        let activity = classify([
            observation(pid: 10, layer: 0, bounds: CGRect(x: 100, y: 100, width: 800, height: 600)),
            observation(pid: 11, layer: 8, bounds: CGRect(x: 400, y: 250, width: 320, height: 180)),
        ], eligible: [10, 11])

        XCTAssertEqual(activity.visiblePIDs, [10, 11])
        XCTAssertTrue(activity.fullscreenPIDs.isEmpty)
    }

    func testDesktopLayersSystemOverlaysAndExcludedRenderersDoNotCount() {
        let activity = classify([
            observation(pid: 10, layer: -2_147_483_643, bounds: display),
            observation(pid: 11, layer: 25, bounds: display),
            observation(pid: 12, layer: 0, bounds: display),
        ], eligible: [10, 11, 12], excluded: [12])

        XCTAssertTrue(activity.visiblePIDs.isEmpty)
        XCTAssertTrue(activity.fullscreenPIDs.isEmpty)
    }

    func testOffscreenTinyAndTransparentWindowsDoNotCount() {
        let activity = classify([
            observation(pid: 10, bounds: CGRect(x: 2_000, y: 0, width: 500, height: 500)),
            observation(pid: 11, bounds: CGRect(x: 10, y: 10, width: 20, height: 20)),
            observation(pid: 12, alpha: 0, bounds: CGRect(x: 10, y: 10, width: 500, height: 500)),
            observation(pid: 13, bounds: CGRect(x: 10, y: 10, width: 500, height: 500), isOnScreen: false),
        ], eligible: [10, 11, 12, 13])

        XCTAssertTrue(activity.visiblePIDs.isEmpty)
    }

    func testOnlyNormalDisplaySizedWindowIsFullscreen() {
        let activity = classify([
            observation(pid: 10, layer: 0, bounds: display.insetBy(dx: 1, dy: 1)),
            observation(pid: 11, layer: 8, bounds: display),
        ], eligible: [10, 11])

        XCTAssertEqual(activity.visiblePIDs, [10, 11])
        XCTAssertEqual(activity.fullscreenPIDs, [10])
    }

    func testCoverageUsesUnionAreaWithoutDoubleCountingOverlappingWindows() {
        let activity = classify([
            observation(pid: 10, bounds: CGRect(x: 0, y: 0, width: 960, height: 1_080)),
            observation(pid: 11, bounds: CGRect(x: 480, y: 0, width: 960, height: 1_080)),
        ], eligible: [10, 11])

        XCTAssertEqual(activity.coverageFractionsByDisplay.count, 1)
        XCTAssertEqual(activity.coverageFractionsByDisplay[0], 0.75, accuracy: 0.000_001)
    }

    func testCoverageIsCalculatedIndependentlyForEachDisplayAndClipped() {
        let secondDisplay = CGRect(x: 1_920, y: 0, width: 1_000, height: 1_000)
        let activity = ApplicationWindowActivityClassifier.classify(
            observations: [
                observation(pid: 10, bounds: CGRect(x: 1_420, y: 0, width: 1_000, height: 1_000)),
            ],
            displayBounds: [display, secondDisplay],
            eligiblePIDs: [10],
            excludedPIDs: []
        )

        XCTAssertEqual(activity.coverageFractionsByDisplay[0], 500_000 / display.area, accuracy: 0.000_001)
        XCTAssertEqual(activity.coverageFractionsByDisplay[1], 0.5, accuracy: 0.000_001)
    }

    func testFullscreenOwnershipIsRecordedPerDisplay() {
        let secondDisplay = CGRect(x: 1_920, y: 0, width: 1_000, height: 1_000)
        let activity = ApplicationWindowActivityClassifier.classify(
            observations: [
                observation(pid: 10, bounds: display),
                observation(pid: 11, bounds: secondDisplay),
            ],
            displayBounds: [display, secondDisplay],
            eligiblePIDs: [10, 11],
            excludedPIDs: []
        )

        XCTAssertEqual(activity.fullscreenPIDsByDisplay, [[10], [11]])
    }

    private func classify(
        _ observations: [ApplicationWindowObservation],
        eligible: Set<pid_t>,
        excluded: Set<pid_t> = []
    ) -> ApplicationWindowActivity {
        ApplicationWindowActivityClassifier.classify(
            observations: observations,
            displayBounds: [display],
            eligiblePIDs: eligible,
            excludedPIDs: excluded
        )
    }

    private func observation(
        pid: pid_t,
        layer: Int = 0,
        alpha: Double = 1,
        bounds: CGRect,
        isOnScreen: Bool = true
    ) -> ApplicationWindowObservation {
        ApplicationWindowObservation(
            ownerPID: pid,
            layer: layer,
            alpha: alpha,
            bounds: bounds,
            isOnScreen: isOnScreen
        )
    }
}

private extension CGRect {
    var area: Double { Double(width * height) }
}
