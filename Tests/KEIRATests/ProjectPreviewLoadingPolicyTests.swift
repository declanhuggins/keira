import XCTest
@testable import KEIRA

final class ProjectPreviewLoadingPolicyTests: XCTestCase {
    func testImmediatePolicyKeepsInspectorQualityButDefersGIFMountOutOfConstruction() {
        let policy = ProjectPreviewLoadingPolicy.immediate

        XCTAssertTrue(policy.permitsHighResolution)
        XCTAssertTrue(policy.permitsAnimatedMount)
        XCTAssertFalse(policy.pausesAnimatedPlayback)
        XCTAssertFalse(policy.mountsAnimatedPreviewSynchronously)
        XCTAssertEqual(policy.animatedMountDelayMilliseconds, 0)
    }

    func testActiveLibraryScrollPausesGIFsAndDefersExpensiveWork() {
        let policy = ProjectPreviewLoadingPolicy.library(
            activity: LibraryGridScrollActivity(
                isScrolling: true,
                permitsPreviewUpgrades: false,
                idleGeneration: 4
            ),
            projectID: "wallpaper-1",
            isLayoutTransitioning: false,
            layoutPreviewUpgradesAreSettled: true
        )

        XCTAssertFalse(policy.permitsHighResolution)
        XCTAssertFalse(policy.permitsAnimatedMount)
        XCTAssertTrue(policy.pausesAnimatedPlayback)
    }

    func testInspectorDefersHighQualityAndGIFMountsDuringLayoutTransition() {
        let transitioning = ProjectPreviewLoadingPolicy.inspector(
            isLayoutTransitioning: true
        )
        XCTAssertFalse(transitioning.permitsHighResolution)
        XCTAssertFalse(transitioning.permitsAnimatedMount)
        XCTAssertTrue(transitioning.pausesAnimatedPlayback)

        let settled = ProjectPreviewLoadingPolicy.inspector(
            isLayoutTransitioning: false
        )
        XCTAssertTrue(settled.permitsHighResolution)
        XCTAssertTrue(settled.permitsAnimatedMount)
        XCTAssertFalse(settled.pausesAnimatedPlayback)
        XCTAssertFalse(settled.mountsAnimatedPreviewSynchronously)
    }

    func testIdleGraceResumesGIFPlaybackBeforeStartingNewExpensiveWork() {
        let policy = ProjectPreviewLoadingPolicy.library(
            activity: LibraryGridScrollActivity(
                isScrolling: false,
                permitsPreviewUpgrades: false,
                idleGeneration: 4
            ),
            projectID: "wallpaper-1",
            isLayoutTransitioning: false,
            layoutPreviewUpgradesAreSettled: true
        )

        XCTAssertFalse(policy.permitsHighResolution)
        XCTAssertFalse(policy.permitsAnimatedMount)
        XCTAssertFalse(policy.pausesAnimatedPlayback)
    }

    func testLayoutTransitionUsesTheSameExpensiveWorkGate() {
        let transitioning = ProjectPreviewLoadingPolicy.library(
            activity: .idle,
            projectID: "wallpaper-1",
            isLayoutTransitioning: true,
            layoutPreviewUpgradesAreSettled: false
        )
        XCTAssertFalse(transitioning.permitsHighResolution)
        XCTAssertFalse(transitioning.permitsAnimatedMount)
        XCTAssertTrue(transitioning.pausesAnimatedPlayback)

        let settling = ProjectPreviewLoadingPolicy.library(
            activity: .idle,
            projectID: "wallpaper-1",
            isLayoutTransitioning: false,
            layoutPreviewUpgradesAreSettled: false
        )
        XCTAssertFalse(settling.permitsHighResolution)
        XCTAssertFalse(settling.permitsAnimatedMount)
        XCTAssertFalse(settling.pausesAnimatedPlayback)
    }

    func testAnimatedMountStaggerIsStableAndBounded() {
        let identifiers = (0..<100).map { "wallpaper-\($0)" }
        let firstPass = identifiers.map(ProjectPreviewLoadingPolicy.animatedMountDelay(for:))
        let secondPass = identifiers.map(ProjectPreviewLoadingPolicy.animatedMountDelay(for:))

        XCTAssertEqual(firstPass, secondPass)
        XCTAssertTrue(firstPass.allSatisfy { (0...108).contains($0) })
        XCTAssertTrue(firstPass.allSatisfy { $0.isMultiple(of: 18) })
        XCTAssertGreaterThan(Set(firstPass).count, 1)
    }
}
