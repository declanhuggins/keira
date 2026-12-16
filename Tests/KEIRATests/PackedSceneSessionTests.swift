import XCTest
@testable import KEIRA

final class PackedSceneSessionTests: XCTestCase {
    func testOnlyExplicitManualFieldsReplaceBindings() throws {
        let scene = Data(#"""
        {"general":{"orthogonalprojection":{"width":640,"height":360}},"objects":[{
         "id":5,"image":"test","origin":{"value":"1 2 3","script":"keep until chosen"},
         "alpha":{"value":1,"user":"opacity"},"visible":{"value":true,"user":"show"}}]}
        """#.utf8)
        let layout = try EditorSceneLayout(json: scene)
        var layer = layout.layers[0]
        XCTAssertEqual(layer.linkedFields, ["origin", "visible", "alpha"])
        layer.manualFields.insert("origin")
        layer.origin = CGPoint(x: 10, y: 20)
        layer.alpha = 0.25
        let result = try layout.applying([layer], to: scene)
        let reopened = try EditorSceneLayout(json: result)
        XCTAssertEqual(reopened.layers[0].linkedFields, ["visible", "alpha"])
        XCTAssertEqual(reopened.layers[0].origin, layer.origin)
        XCTAssertEqual(reopened.layers[0].alpha, 0.25)
    }

    @MainActor
    func testEditUnregisteredCopyAndUndoWithLayerChanges() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let folder = root.appendingPathComponent("12345")
            try writeJSON(["type": "scene", "title": "Layer test", "file": "scene.json"],
                          to: folder.appendingPathComponent("project.json"))
            let scene = Data(#"""
            {"camera":{"eye":"0 0 1","up":"0 1 0"},"general":{"orthogonalprojection":{"width":640,"height":360}},
             "objects":[{"id":8,"image":"models/test.json","origin":"160 180 -3","size":"100 20","angles":"0 0 0"},
                        {"id":9,"text":"Child","parent":8},{"id":2,"sound":["music.ogg"],"origin":"320 180 0"}]}
            """#.utf8)
            var package = Data([8, 0, 0, 0]) + Data("PKGV0023".utf8)
            package += [UInt32(1), 10].withUnsafeBytes { Data($0) }
            package += Data("scene.json".utf8)
            package += [UInt32(0), UInt32(scene.count)].withUnsafeBytes { Data($0) }
            package += scene
            let original = folder.appendingPathComponent("scene.pkg")
            try package.write(to: original)
            let project = try ProjectParser().parse(directoryURL: folder)
            let suite = UUID().uuidString
            let d = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { d.removePersistentDomain(forName: suite) }
            let settings = UserSettings(defaults: d)
            settings.enablesExperimentalSceneRuntime = false
            let store = WallpaperStore(settings: settings, startsAutomatically: false,
                propertyPersistence: .init(fileURL: root.appendingPathComponent("v.json")),
                presentationPersistence: .init(fileURL: root.appendingPathComponent("p.json")),
                applicationRulesPersistence: .init(fileURL: root.appendingPathComponent("r.json")),
                favoritesPersistence: .init(fileURL: root.appendingPathComponent("f.json")),
                hiddenPersistence: .init(fileURL: root.appendingPathComponent("h.json")),
                playlistPersistence: .init(fileURL: root.appendingPathComponent("playlists.json")),
                discoverInstalledLibraries: false, macOSWallpaperDiscoverer: { [] })
            let controller = WallpaperEditorWindowController()
            let ready = expectation(description: "Present the imported scene")
            var presented: EditorSession?
            controller.prepare(store: store, editing: project) { session in
                XCTAssertFalse(session.busy)
                XCTAssertEqual(session.packed?.title, "Layer test — Edit")
                presented = session
                ready.fulfill()
            }
            XCTAssertNil(presented, "Do not present the example while loading")
            await fulfillment(of: [ready], timeout: 5)
            let editor = try XCTUnwrap(presented)
            let state = try XCTUnwrap(editor.packed)
            let copy = state.copy
            defer { editor.closed() }
            state.startPreview()
            XCTAssertFalse(state.preview.updating)
            XCTAssertEqual(state.selection, 0)
            XCTAssertNil(state.layers.last?.origin)
            XCTAssertFalse(state.canRemove)
            var layer = try XCTUnwrap(state.selected)
            XCTAssertTrue(layer.contains(CGPoint(x: 196, y: 179)))
            for x in 1...30 {
                layer.origin = CGPoint(x: 160 + x, y: 180)
                state.change(layer, key: "drag-1")
            }
            editor.undo.undo()
            XCTAssertFalse(editor.dirty)
            editor.undo.redo()
            XCTAssertEqual(state.selected?.origin, CGPoint(x: 190, y: 180))
            layer.rotation = 90
            XCTAssertFalse(layer.contains(CGPoint(x: 226, y: 179)))
            state.insert(duplicate: layer)
            XCTAssertNotEqual(state.selected?.objectID, layer.objectID)
            state.move(-1)
            XCTAssertEqual(state.layers[2].rotation, 90)
            state.insert()
            let name = try XCTUnwrap(state.selected)
            let text = state.binding(name, \.text, fallback: "")
            text.wrappedValue = "New text"
            state.remove()
            text.wrappedValue = "Stale binding"
            XCTAssertEqual(state.layers.count, 4)
            editor.undo.undo()
            XCTAssertEqual(state.selected?.text, "New text")
            let local = try copy.publish(state.layers, title: "Edited", into: root)
            let reopened = try EditorSceneCopy(local)
            XCTAssertEqual(reopened.scene.layers.map(\.objectID), state.layers.map(\.objectID))
            XCTAssertEqual(reopened.scene.layers[2].rotation ?? -1, 90, accuracy: 0.001)
            XCTAssertEqual(reopened.scene.layers.last?.text, "New text")
            XCTAssertEqual(try Data(contentsOf: original), package)
        }
    }
}
