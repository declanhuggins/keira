import WebKit
import XCTest
@testable import Keira

@MainActor
final class EditorDraftViewportTests: XCTestCase {
    func testZoomKeepsAnchorAfterPanAndFitRestoresOrigin() {
        let viewport = EditorDraftViewport()
        let size = CGSize(width: 640, height: 360)
        let anchor = CGPoint(x: 120, y: 60)
        viewport.move(x: 10, y: -20, size: size)
        viewport.zoom(by: 2, around: anchor, size: size)
        XCTAssertEqual((anchor.x - viewport.pan.x) / viewport.zoom, 110)
        XCTAssertEqual((anchor.y - viewport.pan.y) / viewport.zoom, 80)
        viewport.fit()
        XCTAssertEqual(viewport.zoom, 1)
        XCTAssertEqual(viewport.pan, .zero)
    }

    func testWebPreviewInteractiveParallaxSoloAndPosterIsolation() async throws {
        try await requireEditorCanvas()
        let session = EditorSession()
        session.newDocument()
        var background = EditorLayer.make(.shape)
        background.color = 0x0000ff
        background.shape = .rectangle
        background.pose = EditorPose()
        var foreground = EditorLayer.make(.shape)
        foreground.color = 0xff0000
        foreground.shape = .rectangle
        foreground.pose.width = 2
        foreground.parallax = 20
        session.insert(background)
        session.insert(foreground)
        let original = session.project
        let canvas = WallpaperEditorCanvas(session: session)
        let coordinator = canvas.makeCoordinator()
        let view = canvas.makePreview(coordinator)
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        defer { WallpaperEditorCanvas.dismantleNSView(view, coordinator: coordinator) }

        func show(interactive: Bool, solo: UUID? = nil) {
            session.interactive = interactive
            coordinator.sync(view, state: .init(project: original, selection: nil, position: 0, started: nil,
                                                 simulate: false, interactive: interactive, soloID: solo))
        }

        // At 2× zoom and -40pt pan, pointer x=200 corresponds to 62.5% of
        // the canvas, so a 20% parallax effect moves the rectangle by 2.5%.
        coordinator.syncViewport(view, zoom: 2, pan: CGPoint(x: -40, y: 0))
        func expect(_ values: [Int]) async throws {
            let clock = ContinuousClock()
            let until = clock.now.advanced(by: .seconds(6))
            var actual = [Int]()
            while clock.now < until {
                let script = """
                (() => {
                  const c=document.querySelector('canvas');
                  if (!c?.onpointermove || c.getBoundingClientRect().width !== 640) return [];
                  c.dispatchEvent(new PointerEvent('pointermove',{clientX:200,clientY:90,bubbles:true}));
                  const color=x=>Array.from(c.getContext('2d').getImageData(x*c.width,c.height/2,1,1).data);
                  return [color(.5)[0],color(.525)[0],color(.2)[2]];
                })()
                """
                actual = (try? await view.evaluateJavaScript(script) as? [Int]) ?? []
                if actual == values { return }
                await Task.yield()
            }
            XCTAssertEqual(actual, values, session.renderError)
        }
        show(interactive: false)
        try await expect([255, 0, 255])
        let fullPoster = try await session.getPoster?()
        XCTAssertNotNil(fullPoster)
        show(interactive: true)
        try await expect([0, 255, 255])
        show(interactive: true, solo: foreground.id)
        try await expect([original.scene.background >> 16, 255, original.scene.background & 255])
        let soloPoster = try await session.getPoster?()
        XCTAssertEqual(soloPoster, fullPoster)
        try await expect([original.scene.background >> 16, 255, original.scene.background & 255])
        XCTAssertEqual(session.project, original)
    }
}
