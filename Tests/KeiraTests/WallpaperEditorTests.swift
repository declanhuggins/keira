import AppKit
import WebKit
import XCTest
@testable import Keira

@MainActor
final class WallpaperEditorTests: XCTestCase {
    func testExportCommandRequiresRenderableNamedLayers() {
        let session = EditorSession()
        session.newDocument()
        XCTAssertFalse(session.canExport)
        session.insert(.make(.shape))
        session.change("Name") { $0.title = "Test" }
        XCTAssertTrue(session.canExport)
        session.renderError = "Preview failed"
        XCTAssertFalse(session.canExport)
        session.renderError = ""
        session.change("Clear name") { $0.title = "  " }
        XCTAssertFalse(session.canExport)
    }

    func testTransformAnimationEditingAndUndo() throws {
        let session = EditorSession()
        session.newDocument()
        let layer = EditorLayer.make(.shape)
        session.insert(layer)
        session.toggleKey()
        session.seek(1)
        session.setPose(EditorPose(x: 90))
        var item = try XCTUnwrap(session.selected)
        XCTAssertEqual(item.keys.count, 2)
        XCTAssertEqual(item.sample(0.25).x, 56.25)
        item.keys[0].curve = .linear
        XCTAssertEqual(item.sample(0.25).x, 60)
        item.keys[0].curve = .hold
        XCTAssertEqual(item.sample(0.25).x, 50)
        XCTAssertEqual(item.sample(1).x, 90)
        session.seek(0.5)
        session.setPose(EditorPose(x: 5))
        XCTAssertEqual(session.selected?.keys.map(\.time), [0, 0.5, 1])
        session.toggleKey()
        XCTAssertEqual(session.selected?.sample(0.5).x, 70)
        session.undo.undo()
        XCTAssertEqual(session.selected?.sample(0.5).x, 5)
        session.undo.redo()
        XCTAssertEqual(session.selected?.sample(0.5).x, 70)
        let end = try XCTUnwrap(session.selected?.keys.last)
        session.moveKey(end.id, to: 0.8)
        session.moveKey(end.id, to: 0)
        XCTAssertEqual(session.selected?.keys.map(\.time), [0, 0.8])
        session.edit("Lock") { $0.locked = true }
        session.deleteLayer()
        XCTAssertEqual(session.selected?.id, layer.id)
        session.closed()
    }

    func testDraftPortableExportAndProjectProperties() throws {
        try withTemporaryDirectory { dir in
            var project = EditorProject(scene: .example)
            project.scene.title = "../../Desktop"
            project.scene.layers[0].name = "</script><script>window.example = 1</script>"
            project.scene.layers[0].exposesVisibility = true
            project.scene.layers[0].audio = 0.4
            let image = try thumbnail()
            try image.write(to: dir.appendingPathComponent("sky.png"))
            let manifest = dir.appendingPathComponent("project.json")
            try writeJSON(["type": "image", "file": "sky.png"], to: manifest)
            project = try EditorMedia.adding(manifest, to: project)
            try FileManager.default.removeItem(at: dir.appendingPathComponent("sky.png"))
            let folder = try EditorFiles.export(project, preview: image, into: dir)
            XCTAssertEqual(folder.lastPathComponent, "Desktop")
            XCTAssertEqual(try EditorFiles.export(project, preview: nil, into: dir).lastPathComponent, "Desktop 2")
            XCTAssertEqual(try EditorFiles.load(folder.appendingPathComponent("Source.keira")), project)
            let item = try ProjectParser().parse(directoryURL: folder)
            XCTAssertEqual(item.kind, .web)
            XCTAssertTrue(item.supportsEditorCopy)
            guard case .draft(let reopened) = try EditorWallpaperImport.load(item) else { return XCTFail() }
            XCTAssertEqual(reopened.project.scene.layers, project.scene.layers)
            XCTAssertEqual(reopened.project.assets, project.assets)
            XCTAssertNotEqual(reopened.project.scene.title, project.scene.title)
            XCTAssertEqual(item.entryURL?.lastPathComponent, "index.html")
            XCTAssertEqual(item.previewURL?.lastPathComponent, "preview.jpg")
            XCTAssertTrue(item.supportsAudioResponse)
            XCTAssertTrue(item.properties.contains { $0.id.hasPrefix("layer") })
            XCTAssertTrue(item.properties.contains { $0.id == "motion" })
            let html = try String(contentsOf: XCTUnwrap(item.entryURL), encoding: .utf8)
            XCTAssertFalse(html.contains("<script>window.example"))
            XCTAssertTrue(html.contains("default-src 'none'"))
        }
    }

    func testLibraryImageBecomesIndependentDraftAndBlocksApplications() throws {
        try withTemporaryDirectory { dir in
            let manifest = dir.appendingPathComponent("project.json")
            let file = dir.appendingPathComponent("photo.png")
            try thumbnail().write(to: file)
            try writeJSON(["type":"image", "workshopid":"12345", "title":"Photo", "file":"photo.png",
                           "contentrating":"Mature"], to: manifest)
            let project = try ProjectParser().parse(directoryURL: dir)
            guard case .draft(let result) = try EditorWallpaperImport.load(project) else { return XCTFail() }
            XCTAssertEqual(result.project.scene.title, "Photo — Edit")
            XCTAssertEqual(result.project.scene.rating, "Mature")
            try FileManager.default.removeItem(at: file)
            XCTAssertNoThrow(try result.project.validate())
            try writeJSON(["type":"application", "file":"ignored.exe"], to: manifest)
            XCTAssertThrowsError(try EditorWallpaperImport.load(project))
            XCTAssertFalse(try ProjectParser().parse(directoryURL: dir).supportsEditorCopy)
        }
    }

    func testAnimatedLayerPresetKeepsKeysAndRegeneratesLayerIdentity() throws {
        let original = EditorProject(scene: .example)
        let layer = try XCTUnwrap(original.scene.layers.first)
        let preset = try original.draft(for: layer.id)
        XCTAssertEqual(preset.scene.layers, [layer])
        var destination = original
        destination.scene.duration = 24
        let combined = try destination.addingLayers(from: preset)
        XCTAssertEqual(combined.scene.duration, 24)
        XCTAssertEqual(combined.scene.layers.count, 3)
        let copied = try XCTUnwrap(combined.scene.layers.first)
        XCTAssertNotEqual(copied.id, layer.id)
        XCTAssertEqual(copied.keys, layer.keys)
        XCTAssertEqual(copied.sample(0.5), layer.sample(0.5))
    }

    func testInvalidDraftAndUnsafeImportFailClosed() throws {
        try withTemporaryDirectory { dir in
            let file = dir.appendingPathComponent("test.keira")
            let link = dir.appendingPathComponent("link.keira")
            try EditorFiles.save(EditorProject(scene: .example), at: file)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            XCTAssertThrowsError(try EditorFiles.load(link))
            XCTAssertThrowsError(try EditorFiles.save(EditorProject(), at: link))
            let manifest = dir.appendingPathComponent("project.json")
            for (type, path) in [("image", "../photo.jpg"), ("web","index.html"), ("video","https://example.org/"), ("application","app")] {
                try writeJSON(["type":type, "file":path], to: manifest)
                XCTAssertThrowsError(try EditorMedia.mediaURL(for: manifest))
            }
            var project = EditorProject(scene: .example)
            project.scene.layers[0].keys[0].time = 1
            XCTAssertThrowsError(try EditorFiles.encode(project))
            project = EditorProject(scene: .example)
            project.scene.layers[1].id = project.scene.layers[0].id
            XCTAssertThrowsError(try EditorFiles.encode(project))
            project.scene.layers = [.make(.image)]
            XCTAssertThrowsError(try EditorFiles.encode(project))
            XCTAssertThrowsError(try EditorMedia.importImage(Data("<svg/>".utf8)))
        }
    }

    func testBoundedMeshImports() throws {
        let quad = Data("mtllib ignored.mtl\nv 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf -4 -3 -2 -1".utf8)
        XCTAssertEqual(try EditorMesh.obj(quad).count, EditorMesh.triangleBytes * 2)
        XCTAssertThrowsError(try EditorMesh.obj(Data("v 1 0 0\nf 1 2 3".utf8)))
        XCTAssertThrowsError(try EditorMesh.obj(Data("v nan 0 0\nf 1 1 1".utf8)))
        XCTAssertEqual(try EditorMesh.glb(binaryMesh()).count, EditorMesh.triangleBytes)
        XCTAssertThrowsError(try EditorMesh.glb(binaryMesh(offset: Int.max)))
        XCTAssertThrowsError(try EditorMesh.glb(binaryMesh(external: true)))
        XCTAssertThrowsError(try EditorMesh.glb(binaryMesh(index: 10)))
    }

    func testLooseSceneImportRetainsSourcesAndRejectsNestedLinks() throws {
        try withTemporaryDirectory { dir in
            let manifest = dir.appendingPathComponent("project.json")
            let scene = dir.appendingPathComponent("scene.json")
            try writeJSON(["type":"scene", "file":"scene.json", "title":"Sky"], to: manifest)
            let objects: [[String:Any]] = [
                ["image":"models/sky.json","name":"Sky","origin":"320 180 0","size":"640 360"],
                ["text":["value":"Hello","script":"ignored"],"origin":"160 90 0","color":"1 0 0"],
                ["image":"external/sky.png"], ["image":"../sky.png"], ["particle":"other.json"]
            ]
            try writeJSON(["general":["orthogonalprojection":["width":640,"height":360]],"objects":objects], to: scene)
            try writeJSON(["material":"materials/sky.json"], to: dir.appendingPathComponent("models/sky.json"))
            try writeJSON(["passes":[["textures":["sky"]]]], to: dir.appendingPathComponent("materials/sky.json"))
            try thumbnail().write(to: dir.appendingPathComponent("materials/sky.png"))
            try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("external"),
                                                       withDestinationURL: dir.appendingPathComponent("materials"))
            let original = try Data(contentsOf: scene)
            let result = try EditorSceneImport.load(manifest)
            XCTAssertEqual(result.skipped, 3)
            XCTAssertEqual(result.project.scene.layers.map(\.kind), [.text, .image])
            let text = try XCTUnwrap(result.project.scene.layers.first)
            XCTAssertEqual(text.pose.x, 25)
            XCTAssertEqual(text.pose.y, 75)
            XCTAssertEqual(text.color, 0xFF0000)
            XCTAssertEqual(text.text, "Hello")
            XCTAssertEqual(try Data(contentsOf: scene), original)
            var project = result.project
            var copy = try XCTUnwrap(project.scene.layers.last)
            copy.id = UUID()
            copy.mask = copy.asset
            copy.fragment = EditorLayer.waves
            project.scene.layers.insert(copy, at: 0)
            XCTAssertNoThrow(try project.validate())
            project.scene.layers[0].mask = UUID()
            XCTAssertThrowsError(try project.validate())
            project.pruneAssets()
            XCTAssertNil(project.scene.layers[0].mask)
        }
    }

    private func binaryMesh(offset: Int = 0, external: Bool = false, index: UInt8 = 2) throws -> Data {
        let header: [String:Any] = [
            "asset": ["version":"2.0"],
            "buffers": [external ? ["uri":"outside.bin"] : [:]],
            "bufferViews": [["buffer":0, "byteOffset":offset, "byteLength":36], ["buffer":0,"byteOffset":36,"byteLength":3]],
            "accessors": [
                ["bufferView":0,"componentType":5126,"type":"VEC3","count":3],
                ["bufferView":1,"componentType":5121,"type":"SCALAR","count":3]
            ],
            "meshes": [["primitives":[["attributes":["POSITION":0],"indices":1]]]]
        ]
        var json = try JSONSerialization.data(withJSONObject: header)
        while json.count % 4 != 0 { json.append(32) }
        let vertices: [Float] = [-1,-1,0, 1,-1,0, 0,1,0]
        let words: [UInt32] = [0x46546c67, 2, UInt32(68 + json.count), UInt32(json.count), 0x4e4f534a]
        var bytes = words.withUnsafeBytes { Data($0) }
        bytes += json
        bytes += [UInt32(40), 0x004e4942].withUnsafeBytes { Data($0) }
        bytes += vertices.withUnsafeBytes { Data($0) }
        bytes.append(contentsOf: [0,1,index,0])
        return bytes
    }

    private func thumbnail(red: Bool = false) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 4,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try XCTUnwrap(bitmap.bitmapData)
        for y in 0..<4 {
            for x in 0..<8 {
                let offset = y * bitmap.bytesPerRow + x * 4
                bytes[offset] = 255
                bytes[offset + 1] = red ? 0 : 255
                bytes[offset + 2] = red ? 0 : 255
                bytes[offset + 3] = 255
            }
        }
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testNativePreviewMaskedImageAndPoster() async throws {
        try await requireEditorCanvas()
        let session = EditorSession()
        let canvas = WallpaperEditorCanvas(session: session)
        let coordinator = canvas.makeCoordinator()
        let view = canvas.makePreview(coordinator)
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        defer { WallpaperEditorCanvas.dismantleNSView(view, coordinator: coordinator) }
        let source = UUID(), matte = UUID()
        var image = EditorLayer.make(.image), mask = EditorLayer.make(.image)
        image.asset = source
        image.mask = matte
        image.fragment = EditorLayer.desaturate
        image.strength = 1
        mask.asset = matte
        mask.visible = false
        let assets = [
            source.uuidString: EditorAsset(kind: .image, bytes: try thumbnail(red: true)),
            matte.uuidString: EditorAsset(kind: .image, bytes: try thumbnail())
        ]
        func apply() {
            let project = EditorProject(scene: EditorScene(background: 0x0000ff, layers: [image, mask]), assets: assets)
            coordinator.sync(view, state: .init(project: project, selection: nil, position: 0, started: nil, simulate: false))
        }
        func waitForPixel(_ check: ([Int]) -> Bool) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(8))
            var pixel: [Int] = []
            while clock.now < deadline {
                if let result = try? await view.evaluateJavaScript(
                    "Array.from(document.querySelector('#scene').getContext('2d').getImageData(40,40,1,1).data)"
                ) as? [Int] {
                    pixel = result
                    if pixel.count == 4 && check(pixel) { return }
                }
                if !session.renderError.isEmpty { break }
                await Task.yield()
            }
            try XCTSkipIf(session.renderError.contains("WebGL 2 is unavailable"), "WebKit reports no WebGL 2 device")
            XCTFail("Expected image pixel, got \(pixel) \(session.renderError)")
        }
        apply()
        try await waitForPixel { $0[0] > 20 && $0[0] == $0[1] && $0[1] == $0[2] }
        image.maskChannel = .inverted
        apply()
        try await waitForPixel { $0 == [0, 0, 255, 255] }
        let bytes = try await session.getPoster?()
        XCTAssertEqual(try EditorMedia.imageSize(XCTUnwrap(bytes)).width, 640)
    }

    func testExportedShaderAndModelPaintThroughOfflineHost() async throws {
        try await requireEditorCanvas()
        try await withTemporaryDirectory { dir in
            var project = EditorProject()
            var shader = EditorLayer.make(.shader)
            shader.fragment = "fragment = vec4(1.,0.,0.,1.);"
            project.scene.layers = [shader]
            let model = dir.appendingPathComponent("test.glb")
            try binaryMesh().write(to: model)
            project = try EditorMedia.adding(model, to: project)
            project.scene.layers[0].speed = 0
            project.scene.layers[0].color = 0x00FF00
            project.scene.layers[0].exposesVisibility = true
            let folder = try EditorFiles.export(project, preview: nil, into: dir)
            let wallpaper = try ProjectParser().parse(directoryURL: folder)
            let renderer = WebWallpaperRenderer(
                entryURL: try XCTUnwrap(wallpaper.entryURL), projectDirectoryURL: folder,
                frameRate: 30, muted: true, userProperties: [:], propertyDefinitions: wallpaper.properties,
                initialViewportSize: CGSize(width: 320, height: 180))
            defer { renderer.stopAndRelease() }
            let view = renderer.webViewForTesting
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(8))
            var loaded = false
            while clock.now < deadline {
                if (try? await view.evaluateJavaScript("Boolean(window.wallpaperPropertyListener && document.getElementById('scene'))") as? Bool) == true {
                    loaded = true
                    break
                }
                await Task.yield()
            }
            XCTAssertTrue(loaded)
            let enabled = try await view.evaluateJavaScript("Boolean(document.createElement('canvas').getContext('webgl2'))")
            try XCTSkipUnless(enabled as? Bool == true, "WebKit reports no WebGL 2 device")
            let sample = """
            (() => {
              const c = document.querySelector('#scene');
              return Array.from(c.getContext('2d').getImageData(c.width/2,c.height/2,1,1).data);
            })()
            """
            @MainActor func centerPixel(when matches: ([Int]) -> Bool) async throws -> [Int] {
                let end = clock.now.advanced(by: .seconds(8))
                var pixel: [Int]
                repeat {
                    let result = try await view.evaluateJavaScript(sample)
                    pixel = try XCTUnwrap(result as? [Int])
                    guard pixel.count == 4 else { throw CocoaError(.coderReadCorrupt) }
                    if matches(pixel) { return pixel }
                    await Task.yield()
                } while clock.now < end
                return pixel
            }
            let green = try await centerPixel { $0[1] > $0[0] }
            XCTAssertGreaterThan(green[1], green[0], "A lit green triangle covers the red shader")
            let id = try XCTUnwrap(wallpaper.properties.first { $0.id.hasPrefix("layer") }?.id)
            // Keep the host's state in sync even if didFinish is still delivering defaults.
            renderer.applyUserProperties([id: .bool(false)])
            let background = try await centerPixel { $0 == [255, 0, 0, 255] }
            XCTAssertEqual(background, [255, 0, 0, 255])
        }
    }
}
