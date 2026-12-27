import AppKit
import WebKit
import XCTest
@testable import Keira

@MainActor
final class EditorWebPropertyTests: XCTestCase {
    func testDraftExportPreservesBindingsAndGeneratesStableOrderedProperties() throws {
        try withTemporaryDirectory { root in
            var caption = EditorLayer.make(.text, name: "Greeting")
            caption.text = "</script><script>window.injection = true</script>"
            caption.color = 0x00FF00
            caption.bindings = [
                .init(field: .text, label: "Message"), .init(field: .color), .init(field: .visible),
                .init(field: .glow, minimum: 0, maximum: 15), .init(field: .blend)
            ]
            let project = EditorProject(scene: EditorScene(layers: [caption]))
            let folder = try EditorFiles.export(project, preview: nil, into: root)
            XCTAssertEqual(try EditorFiles.load(folder.appendingPathComponent("Source.keira")), project)
            let item = try ProjectParser().parse(directoryURL: folder)
            let properties = item.properties
            XCTAssertEqual(properties.map(\.kind), [.slider, .text, .color, .bool, .slider, .combo])
            XCTAssertEqual(properties.map(\.id), ["motion"] + project.scene.webControls.map(\.id))
            XCTAssertEqual(properties[1].title, "Message")
            XCTAssertEqual(properties[1].value, .string(caption.text))
            XCTAssertEqual(properties[2].value, .string("0.0 1.0 0.0"))
            XCTAssertEqual(properties[3].id, "layer" + caption.id.uuidString.replacingOccurrences(of: "-", with: ""))
            XCTAssertEqual(properties[4].maximum, 15)
            XCTAssertEqual(properties[4].sliderStep, 0.01)
            XCTAssertEqual(properties[4].sliderPrecision, 2)
            XCTAssertEqual(properties[5].options.map(\.value), EditorLayer.Blend.allCases.map { .string($0.rawValue) })
            let html = try String(contentsOf: XCTUnwrap(item.entryURL), encoding: .utf8)
            XCTAssertFalse(html.contains("<script>window.injection"))

            var renamed = caption
            renamed.name = "New name"
            renamed.bindings.reverse()
            XCTAssertEqual(EditorScene(layers: [renamed]).webControls.map(\.id), project.scene.webControls.map(\.id).reversed())
            let combined = try project.addingLayers(from: project)
            XCTAssertEqual(Set(combined.scene.webControls.map(\.id)).count, 10)
        }
    }

    func testLegacyVisibilityAndInvalidProperties() throws {
        var layer = EditorLayer.make(.shape)
        layer.exposesVisibility = true
        let data = try JSONEncoder().encode(layer)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("webBindings"))
        let legacy = try JSONDecoder().decode(EditorLayer.self, from: data)
        XCTAssertEqual(legacy.bindings, [.init(field: .visible)])
        XCTAssertTrue(legacy.isValid)
        layer.bindings = [.init(field: .color), .init(field: .color)]
        XCTAssertFalse(layer.isValid)
        layer.bindings = [.init(field: .text)]
        XCTAssertFalse(layer.isValid)
        layer.bindings = [.init(field: .color, label: String(repeating: "é", count: 65))]
        XCTAssertFalse(layer.isValid)
        layer.bindings = [.init(field: .parallax, maximum: 21)]
        XCTAssertFalse(layer.isValid)
        layer.bindings = [.init(field: .opacity, minimum: 1, maximum: 1)]
        XCTAssertFalse(layer.isValid)
        layer.bindings = [.init(field: .opacity, minimum: 0.2, maximum: 0.7)]
        XCTAssertEqual(layer.bindings.first?.range(for: layer), 0.2...1)
        layer.bindings = [.init(field: .size)]
        XCTAssertFalse(layer.isValid)
        let layers = (0..<EditorProject.maxLayers).map { _ in
            var item = EditorLayer.make(.particles)
            item.bindings = EditorWebBinding.Field.allCases.filter { $0.applies(to: item) }.map { .init(field: $0) }
            return item
        }
        XCTAssertTrue(layers.allSatisfy(\.isValid))
        XCTAssertThrowsError(try EditorProject(scene: EditorScene(layers: layers)).validate())
    }

    private func waitForPixel(_ view: WKWebView, x: Double = 0.5, y: Double = 0.5,
                              _ matches: ([Int]) -> Bool) async throws {
        try await requireEditorCanvas()
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        let sample = """
        (() => {
          const c = document.querySelector('#scene');
          return c && Array.from(c.getContext('2d').getImageData(c.width*\(x),c.height*\(y),1,1).data);
        })()
        """
        var pixel: [Int] = []
        repeat {
            if let value = try? await view.evaluateJavaScript(sample) as? [Int], value.count == 4 {
                pixel = value
                if matches(value) { return }
            }
            await Task.yield()
        } while ContinuousClock.now < deadline
        XCTFail("Unexpected pixel \(pixel) at \(x), \(y)")
    }

    func testOfflineHostDeliversIncrementalChangesAndRestoresDefaults() async throws {
        try await withTemporaryDirectory { root in
            var shape = EditorLayer.make(.shape)
            shape.color = 0xFF0000
            shape.shape = .rectangle
            shape.bindings = [.init(field: .color), .init(field: .opacity), .init(field: .offsetX), .init(field: .shape)]
            let project = EditorProject(scene: EditorScene(background: 0, layers: [shape]))
            let ids = project.scene.webControls.map(\.id)
            let folder = try EditorFiles.export(project, preview: nil, into: root)
            let wallpaper = try ProjectParser().parse(directoryURL: folder)
            let renderer = WebWallpaperRenderer(
                entryURL: try XCTUnwrap(wallpaper.entryURL), projectDirectoryURL: folder,
                frameRate: 30, muted: true, userProperties: [:], propertyDefinitions: wallpaper.properties,
                initialViewportSize: CGSize(width: 320, height: 180))
            defer { renderer.stopAndRelease() }
            let view = renderer.webViewForTesting
            try await waitForPixel(view) { $0 == [255, 0, 0, 255] }
            var values: [String: JSONValue] = [ids[0]: .string("0 1 0")]
            renderer.applyUserProperties(values)
            try await waitForPixel(view) { $0 == [0, 255, 0, 255] }
            values[ids[1]] = .number(0.5)
            renderer.applyUserProperties(values)
            try await waitForPixel(view) { (126...129).contains($0[1]) && $0[0] == 0 }
            values[ids[2]] = .number(25)
            renderer.applyUserProperties(values)
            try await waitForPixel(view) { $0 == [0, 0, 0, 255] }
            try await waitForPixel(view, x: 0.9, y: 0.75) { $0[1] > 100 }
            values[ids[3]] = .string("diamond")
            renderer.applyUserProperties(values)
            try await waitForPixel(view, x: 0.9, y: 0.75) { $0 == [0, 0, 0, 255] }
            renderer.applyUserProperties([:])
            try await waitForPixel(view) { $0 == [255, 0, 0, 255] }
        }
    }

    func testInteractivePropertyPreviewDoesNotChangePosterOrAnimatedDefault() async throws {
        let session = EditorSession()
        let canvas = WallpaperEditorCanvas(session: session)
        let coordinator = canvas.makeCoordinator()
        let view = canvas.makePreview(coordinator)
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        defer { WallpaperEditorCanvas.dismantleNSView(view, coordinator: coordinator) }
        var shape = EditorLayer.make(.shape)
        shape.color = 0xFF0000
        shape.setKey(EditorPose(opacity: 0.5), at: 0)
        shape.bindings = [.init(field: .color), .init(field: .opacity)]
        let project = EditorProject(scene: EditorScene(background: 0, layers: [shape]))
        let ids = project.scene.webControls.map(\.id)
        func sync(_ values: [String: JSONValue]) {
            coordinator.sync(view, state: .init(project: project, selection: nil, position: 0, started: nil,
                                                simulate: false, interactive: true, propertyPreview: values))
        }
        sync([ids[0]: .string("0 1 0"), ids[1]: .number(0.5)])
        try await waitForPixel(view) { (62...65).contains($0[1]) && $0[0] == 0 }
        let poster = try await session.getPoster?()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(poster)))
        let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.redComponent, color.greenComponent)
        try await waitForPixel(view) { (62...65).contains($0[1]) && $0[0] == 0 }
        sync([:])
        try await waitForPixel(view) { (126...129).contains($0[0]) && $0[1] == 0 }
    }
}
