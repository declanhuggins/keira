import AppKit
import XCTest
@testable import KEIRA

@MainActor
final class RendererHostPresentationTests: XCTestCase {
    func testInstallLaysOutRendererBeforeStartingPlayback() throws {
        let host = RendererHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let renderer = PresentationTestRenderer()

        host.install(renderer, playing: true)

        let wrapper = try XCTUnwrap(renderer.view.superview)
        XCTAssertEqual(wrapper.frame, host.bounds)
        XCTAssertEqual(renderer.view.frame, wrapper.bounds)
        XCTAssertEqual(renderer.boundsObservedWhenPlaybackStarted, host.bounds)
    }

    func testReusedHostStartsPlaybackWithTheIncomingCrop() throws {
        let host = RendererHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        host.install(PresentationTestRenderer(), playing: true,
                     presentation: .init(scaling: .free, horizontalPosition: 0.5, verticalPosition: 0.5))
        let next = PresentationTestRenderer()
        host.install(next, playing: true, presentation: .init(scaling: .fill))
        XCTAssertEqual(next.transformAtStart, .identity)
        XCTAssertEqual(next.scaling, .fill)
    }

    func testPresentationUsesWrapperAndUpdatesRendererLive() throws {
        let host = RendererHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let renderer = PresentationTestRenderer()
        host.install(renderer, playing: true)
        host.layoutSubtreeIfNeeded()

        var presentation = WallpaperPresentation.default
        presentation.scaling = .free
        presentation.zoom = 1.5
        presentation.horizontalPosition = 0.25
        presentation.verticalPosition = -0.5
        presentation.isFlippedHorizontally = true
        presentation.audioVolume = 0.4
        presentation.playbackRate = 1.25
        host.applyPresentation(presentation)

        let wrapper = try XCTUnwrap(renderer.view.superview)
        XCTAssertFalse(wrapper === host)
        XCTAssertEqual(renderer.scaling, .free)
        XCTAssertEqual(renderer.volume, 0.4)
        XCTAssertEqual(renderer.playbackRate, 1.25)

        let transform = try XCTUnwrap(wrapper.layer?.affineTransform())
        XCTAssertEqual(transform.a, -1.5, accuracy: 0.0001)
        XCTAssertEqual(transform.d, 1.5, accuracy: 0.0001)
        XCTAssertEqual(transform.tx, 1_200, accuracy: 0.0001)
        XCTAssertEqual(transform.ty, -450, accuracy: 0.0001)

        // The original wallpaper center moves only by the requested viewport
        // translation; zoom and flip do not drag it toward a corner.
        let transformedCenter = CGPoint(x: 400, y: 300).applying(transform)
        XCTAssertEqual(transformedCenter.x, 600, accuracy: 0.0001)
        XCTAssertEqual(transformedCenter.y, 0, accuracy: 0.0001)
    }

    func testHalfFreePositionMovesHalfAViewportAndAppliesFilter() throws {
        let host = RendererHostView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        let renderer = PresentationTestRenderer()
        host.install(renderer, playing: false)

        var presentation = WallpaperPresentation.default
        presentation.scaling = .free
        presentation.horizontalPosition = -0.5
        presentation.imageFilter = .sepiaModern
        host.applyPresentation(presentation)

        let layer = try XCTUnwrap(renderer.view.superview?.layer)
        XCTAssertEqual(layer.affineTransform().tx, -500, accuracy: 0.0001)
        XCTAssertEqual(layer.filters?.count, 1)
    }

    func testSwitchingAwayFromSpatialEffectClearsItsLayerFilters() throws {
        let host = RendererHostView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        let first = PresentationTestRenderer()
        host.install(first, playing: true, presentation: .init(imageFilter: .neonTrace))
        let layer = try XCTUnwrap(first.view.superview?.layer)
        XCTAssertEqual(layer.filters?.count, 3)
        host.applyPresentation(.init(imageFilter: .neonTrace, imageFilterStrength: 0))
        XCTAssertTrue(layer.filters?.isEmpty ?? true)
        host.applyPresentation(.init(imageFilter: .beach))
        XCTAssertEqual(layer.filters?.count, 1)
        host.install(PresentationTestRenderer(), playing: true)
        XCTAssertTrue(layer.filters?.isEmpty ?? true)
    }

    func testNonFreeAlignmentClearsOffsetAndZoomButKeepsFlip() throws {
        let host = RendererHostView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let renderer = PresentationTestRenderer()
        host.install(renderer, playing: false)

        var presentation = WallpaperPresentation.default
        presentation.scaling = .fit
        presentation.zoom = 1.8
        presentation.horizontalPosition = 0.8
        presentation.verticalPosition = -0.7
        presentation.isFlippedHorizontally = true
        host.applyPresentation(presentation)

        let transform = try XCTUnwrap(renderer.view.superview?.layer?.affineTransform())
        XCTAssertEqual(transform.a, -1, accuracy: 0.0001)
        XCTAssertEqual(transform.d, 1, accuracy: 0.0001)
        XCTAssertEqual(transform.tx, 800, accuracy: 0.0001)
        XCTAssertEqual(transform.ty, 0, accuracy: 0.0001)

        let transformedCenter = CGPoint(x: 400, y: 300).applying(transform)
        XCTAssertEqual(transformedCenter.x, 400, accuracy: 0.0001)
        XCTAssertEqual(transformedCenter.y, 300, accuracy: 0.0001)
    }
}

@MainActor
private final class PresentationTestRenderer: WallpaperRenderer {
    let view = NSView(frame: .zero)
    var scaling: WallpaperScaling?
    var volume: Double?
    var playbackRate: Double?
    var boundsObservedWhenPlaybackStarted: CGRect?

    var transformAtStart: CGAffineTransform?
    func play() {
        boundsObservedWhenPlaybackStarted = view.bounds
        transformAtStart = view.superview?.layer?.affineTransform()
    }
    func pause() {}
    func stopAndRelease() {}
    func setMuted(_ muted: Bool) {}
    func setScaling(_ scaling: WallpaperScaling) { self.scaling = scaling }
    func setVolume(_ volume: Double) { self.volume = volume }
    func setPlaybackRate(_ rate: Double) { playbackRate = rate }
    func applyUserProperties(_ properties: [String: JSONValue]) {}
}
