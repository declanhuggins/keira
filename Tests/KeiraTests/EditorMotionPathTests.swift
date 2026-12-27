import WebKit
import XCTest
@testable import Keira

@MainActor
final class EditorMotionPathTests: XCTestCase {
    func testFadeOrDifferentEndPoseIsNotAClosingPoint() {
        var path = EditorMotionPath(layer: .make(.shape))
        for _ in 0..<4 { path.append(CGPoint(x: 50, y: 50)) }
        XCTAssertFalse(path.closed)
        path.layer.keys[1].pose.x = 80
        path.layer.keys[3].pose.opacity = 0
        XCTAssertFalse(path.closed)
        path.toggleLoop()
        XCTAssertEqual(path.layer.keys.count, 5)
        path.toggleLoop()
        XCTAssertEqual(path.layer.keys.last?.pose.opacity, 0)
    }

    func testClosedPathsKeepTheSeamEditableAndSmooth() throws {
        var path = EditorMotionPath(layer: .make(.shape))
        path.orbit()
        XCTAssertEqual(path.count, 8)
        XCTAssertTrue(path.closed)
        XCTAssertEqual(path.layer.sample(0), path.layer.sample(1))
        let first = path.layer.sample(0.0001), last = path.layer.sample(0.9999)
        XCTAssertEqual(first.x, last.x, accuracy: 0.0001)
        XCTAssertEqual(first.y + last.y, 100, accuracy: 0.0001)
        path.move(0, to: CGPoint(x: 75, y: 40))
        XCTAssertEqual(path.layer.keys.last?.pose.x, 75)
        path.remove()
        XCTAssertTrue(path.closed)
        XCTAssertEqual(path.count, 7)
        path.toggleLoop()
        XCTAssertFalse(path.closed)
        XCTAssertEqual(path.layer.keys.last?.time, 1)
        XCTAssertTrue(path.layer.isValid)
        let project = EditorProject(scene: EditorScene(layers: [path.layer]))
        XCTAssertEqual(try JSONDecoder().decode(EditorProject.self, from: EditorFiles.encode(project)), project)
    }

    func testCurvedPositionPreservesOtherChannelsAndMatchesCanvas() async throws {
        var layer = EditorLayer.make(.shape)
        layer.color = 0xFF0000
        layer.shape = .rectangle
        layer.pose.width = 3
        layer.pose.height = 3
        var path = EditorMotionPath(layer: layer)
        for point in [(10, 10), (25, 50), (75, 50), (90, 10)] {
            path.append(CGPoint(x: point.0, y: point.1))
        }
        path.layer.keys[1].pose.opacity = 0.8
        let pose = path.layer.sample(0.5)
        XCTAssertEqual(pose.x, 50, accuracy: 0.001)
        XCTAssertEqual(pose.y, 55, accuracy: 0.001)
        XCTAssertEqual(pose.opacity, 0.9, accuracy: 0.001)
        try await requireEditorCanvas()
        let session = EditorSession()
        session.newDocument()
        session.insert(path.layer)
        session.seek(0.5)
        let canvas = WallpaperEditorCanvas(session: session)
        let coordinator = canvas.makeCoordinator()
        let view = canvas.makePreview(coordinator)
        view.frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        defer { WallpaperEditorCanvas.dismantleNSView(view, coordinator: coordinator) }
        coordinator.sync(view, state: .init(project: session.project, selection: nil, position: 0.5,
                                             started: nil, simulate: false))
        let until = ContinuousClock.now.advanced(by: .seconds(6))
        let script = """
            (() => {
              const c=document.querySelector('canvas');
              const red=y=>c.getContext('2d').getImageData(c.width*.5,c.height*y,1,1).data[0];
              return red(.55)>200 && red(.5)<50;
            })()
            """
        while ContinuousClock.now < until {
            if (try? await view.evaluateJavaScript(script) as? Bool) == true { return }
            await Task.yield()
        }
        XCTFail("Canvas did not draw at the curved midpoint. \(session.renderError)")
    }
}
