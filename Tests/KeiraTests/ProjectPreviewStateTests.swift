import Foundation
import XCTest
@testable import Keira

final class ProjectPreviewStateTests: XCTestCase {
    @MainActor
    func testRebuiltInspectorSeedsFromWindowScopedDecodedPreview() {
        let previousURL = URL(fileURLWithPath: "/tmp/previous.png")
        let incoming = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/incoming.png"),
            contentRevision: 1
        )
        let continuity = ProjectPreviewContinuity()
        let previousImage = makeTestImage()
        continuity.retain(previousImage, sourceURL: previousURL, quality: .high)

        let snapshot = continuity.snapshot
        let state = ProgressiveProjectPreviewState(
            request: incoming,
            cachedImage: Optional<CGImage>.none,
            cachedQuality: nil,
            retainedImage: snapshot?.image,
            retainedURL: snapshot?.sourceURL
        )

        XCTAssertTrue(state.image === previousImage)
        XCTAssertEqual(state.representedURL, previousURL)
        XCTAssertTrue(state.isActive(incoming))
        XCTAssertNil(state.quality(for: incoming))
    }

    func testLayerPlanKeepsSwiftUIStillBehindMountedAnimationForGlassSampling() {
        XCTAssertEqual(
            ProjectPreviewLayerPlan.resolve(
                hasDecodedStill: true,
                hasMountedAnimation: true
            ),
            ProjectPreviewLayerPlan(
                rendersPlaceholder: false,
                rendersSwiftUIStill: true,
                rendersAnimatedOverlay: true
            )
        )
    }

    func testLayerPlanDoesNotMountMissingPreviewLayers() {
        XCTAssertEqual(
            ProjectPreviewLayerPlan.resolve(
                hasDecodedStill: false,
                hasMountedAnimation: false
            ),
            ProjectPreviewLayerPlan(
                rendersPlaceholder: true,
                rendersSwiftUIStill: false,
                rendersAnimatedOverlay: false
            )
        )
    }

    func testSameSourceRevisionKeepsCurrentImageUntilReplacementArrives() {
        let url = URL(fileURLWithPath: "/tmp/preview.png")
        let first = ProjectPreviewRequestID(url: url, contentRevision: 1)
        let refreshed = ProjectPreviewRequestID(url: url, contentRevision: 2)
        var state = ProgressiveProjectPreviewState(
            request: first,
            cachedImage: "existing-high",
            cachedQuality: .high
        )

        state.begin(refreshed, cachedImage: nil, cachedQuality: nil)

        XCTAssertEqual(state.image, "existing-high")
        XCTAssertNil(state.quality(for: refreshed))
        XCTAssertTrue(state.accept("replacement-low", quality: .low, for: refreshed))
        XCTAssertEqual(state.image, "replacement-low")
    }

    func testDifferentSourceKeepsPreviousImageUntilReplacementArrives() {
        let first = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/first.png"),
            contentRevision: 1
        )
        let second = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/second.png"),
            contentRevision: 1
        )
        var state = ProgressiveProjectPreviewState(
            request: first,
            cachedImage: "first",
            cachedQuality: .high
        )

        XCTAssertNil(state.image(representing: second.url))
        state.begin(second, cachedImage: nil, cachedQuality: nil)
        XCTAssertEqual(state.image, "first")
        XCTAssertEqual(state.representedURL, first.url)

        state.begin(second, cachedImage: "second-cached", cachedQuality: .low)
        XCTAssertEqual(state.image, "second-cached")
        XCTAssertEqual(state.quality(for: second), .low)
        XCTAssertEqual(state.transitionImage, "first")
        XCTAssertEqual(state.transitionURL, first.url)

        state.completeTransition(for: second)
        XCTAssertNil(state.transitionImage)
        XCTAssertNil(state.transitionURL)
    }

    func testRapidReplacementUsesLastVisibleThumbnailAsOpaqueTransitionBase() {
        let first = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/first.png"),
            contentRevision: 1
        )
        let second = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/second.png"),
            contentRevision: 1
        )
        let third = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/third.png"),
            contentRevision: 1
        )
        var state = ProgressiveProjectPreviewState(
            request: first,
            cachedImage: "first",
            cachedQuality: .high
        )

        state.begin(second, cachedImage: "second", cachedQuality: .low)
        state.begin(third, cachedImage: "third", cachedQuality: .low)

        XCTAssertEqual(state.image, "third")
        XCTAssertEqual(state.transitionImage, "second")
        XCTAssertEqual(state.transitionURL, second.url)

        state.completeTransition(for: second)
        XCTAssertEqual(state.transitionImage, "second")
        state.completeTransition(for: third)
        XCTAssertNil(state.transitionImage)
    }

    func testLayerPlanHidesPlaceholderWhileOutgoingThumbnailIsRetained() {
        XCTAssertEqual(
            ProjectPreviewLayerPlan.resolve(
                hasDecodedStill: false,
                hasTransitionStill: true,
                hasMountedAnimation: false
            ),
            ProjectPreviewLayerPlan(
                rendersPlaceholder: false,
                rendersSwiftUIStill: false,
                rendersAnimatedOverlay: false
            )
        )
    }

    func testMissingPreviewClearsPreviousImageImmediately() {
        let first = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/first.png"),
            contentRevision: 1
        )
        let missing = ProjectPreviewRequestID(url: nil, contentRevision: 1)
        var state = ProgressiveProjectPreviewState(
            request: first,
            cachedImage: "first",
            cachedQuality: .high
        )

        state.begin(missing, cachedImage: nil, cachedQuality: nil)

        XCTAssertNil(state.image)
        XCTAssertNil(state.representedURL)
    }

    func testFailedReplacementClearsTransitionalImageButNotCurrentImage() {
        let first = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/first.png"),
            contentRevision: 1
        )
        let second = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/second.png"),
            contentRevision: 1
        )
        var state = ProgressiveProjectPreviewState(
            request: first,
            cachedImage: "first",
            cachedQuality: .high
        )

        state.begin(second, cachedImage: nil, cachedQuality: nil)
        state.fail(second)

        XCTAssertNil(state.image)
        XCTAssertNil(state.representedURL)

        XCTAssertTrue(state.accept("second", quality: .low, for: second))
        state.fail(second)
        XCTAssertEqual(state.image, "second")
    }

    func testStaleAsyncResultCannotReplaceNewerRequest() {
        let oldRequest = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/old.png"),
            contentRevision: 1
        )
        let currentRequest = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/current.png"),
            contentRevision: 1
        )
        var state = ProgressiveProjectPreviewState<String>(
            request: oldRequest,
            cachedImage: nil,
            cachedQuality: nil
        )
        state.begin(
            currentRequest,
            cachedImage: "current-cached",
            cachedQuality: .low
        )

        XCTAssertFalse(state.accept("stale-high", quality: .high, for: oldRequest))
        XCTAssertEqual(state.image, "current-cached")
        XCTAssertTrue(state.isActive(currentRequest))
    }

    func testLateLowResultCannotDowngradeCurrentHighImage() {
        let request = ProjectPreviewRequestID(
            url: URL(fileURLWithPath: "/tmp/preview.png"),
            contentRevision: 1
        )
        var state = ProgressiveProjectPreviewState(
            request: request,
            cachedImage: "high",
            cachedQuality: .high
        )

        XCTAssertFalse(state.accept("late-low", quality: .low, for: request))
        XCTAssertEqual(state.image, "high")
        XCTAssertEqual(state.quality(for: request), .high)
    }

    private func makeTestImage() -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

}
