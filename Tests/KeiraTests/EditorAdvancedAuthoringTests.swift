import JavaScriptCore
import WebKit
import XCTest
@testable import Keira

@MainActor
final class EditorAdvancedAuthoringTests: XCTestCase {
    func testPuppetIKConservesBonesAndLoopingSpringMatchesWebPlayer() throws {
        var rig = EditorPuppet()
        let size = CGSize(width: 480, height: 320)
        let start = rig.pose(0, size: size, rest: true)
        let target = CGPoint(x: 314, y: 147)
        rig.reach(target, tip: 1, at: 0.35, size: size, chain: true)
        XCTAssertTrue(rig.isValid)
        let pose = rig.pose(0.35, size: size)
        XCTAssertLessThan(hypot(pose[1].tip.x - target.x, pose[1].tip.y - target.y), 0.5)
        for (rest, moved) in zip(start,pose) {
            XCTAssertEqual(hypot(rest.tip.x-rest.base.x, rest.tip.y-rest.base.y),
                           hypot(moved.tip.x-moved.base.x, moved.tip.y-moved.base.y), accuracy: 0.0001)
        }
        XCTAssertEqual(rig.bones[1].deflection(0), rig.bones[1].deflection(1), accuracy: 1e-8)
        rig.bones[0].set(24, at: 0.77)
        rig.bones[1].set(-3, at: 1)
        rig.paint(at: CGPoint(x: 240, y: 80), size: size, bone: 1, radius: 9, strength: 1)
        rig.subdivide(40)
        XCTAssertTrue(rig.isValid)
        let i = 10*41+20
        XCTAssertEqual(rig.owners[i], 1)
        XCTAssertEqual(rig.weights[i], 1)
        let js = try XCTUnwrap(JSContext())
        let json = String(decoding: try JSONEncoder().encode(rig), as: UTF8.self)
        js.evaluateScript("const clamp=(x,a,b)=>Math.max(a,Math.min(b,x)),lerp=(x,y,t)=>x+(y-x)*t;\n" + EditorPlayer.modelPlayer + "\n" + EditorPuppet.runtime)
        XCTAssertEqual(js.evaluateScript("typeof skinPose + ' ' + typeof puppetSkinPose")?.toString(), "function function")
        js.evaluateScript("const model=makeSkin(\(json),1.5);")
        for t in [0.0,0.35,0.61,1.0] {
            let joints = rig.pose(t, size: size)
            js.evaluateScript("puppetSkinPose(model,\(t));")
            let x = try XCTUnwrap(js.evaluateScript("model.points[\(4*i)]")?.toDouble())
            let y = try XCTUnwrap(js.evaluateScript("model.points[\(4*i+1)]")?.toDouble())
            let angle = joints[1].angle
            let dy = 80 - start[1].base.y
            XCTAssertEqual((1+1.5*x)*240, joints[1].base.x - dy*sin(angle), accuracy: 0.001)
            XCTAssertEqual((1-1.5*y)*160, joints[1].base.y + dy*cos(angle), accuracy: 0.001)
        }
        XCTAssertNil(js.exception)
    }

    func testMalformedPuppetTreesWeightsAndTimesAreRejected() throws {
        var image = EditorLayer.make(.image)
        image.puppet = .init()
        XCTAssertTrue(image.isValid)
        image.puppet?.bones[1].parent = 1
        XCTAssertFalse(image.isValid)
        image.puppet = .init()
        image.puppet?.grid = Int.max
        XCTAssertFalse(image.isValid)
        image.puppet = .init()
        image.puppet?.weights = [1]
        XCTAssertFalse(image.isValid)
        image.puppet = .init()
        image.puppet?.bones[1].keys = [.init(time: 0.5, angle: 0), .init(time: 0.5, angle: 2)]
        XCTAssertFalse(image.isValid)
        var text = EditorLayer.make(.text)
        text.lettering = .init()
        XCTAssertTrue(text.isValid)
        text.lettering?.offset = .nan
        XCTAssertFalse(text.isValid)
        text.puppet = .init()
        text.lettering = nil
        XCTAssertFalse(text.isValid)
    }

    func testNativeRouteFollowsReopensAndDetachesWithoutDamagingForeignBindings() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let copy = try EditorSceneCopy(title: "Path", width: 640, height: 360, background: 0)
            let path = copy.scene.newRoute(id: 1, objectID: 2)
            var item = copy.scene.newLayer(id: 2, objectID: 3)
            let old = item.origin
            item.follow(2)
            item.following?.align = true
            item.following?.mode = "mirror"
            let saved = try copy.publish(copy.scene.layers + [path, item], title: "Test", into: root)
            let reopened = try EditorSceneCopy(saved)
            var layers = reopened.scene.layers
            XCTAssertEqual(layers[1].route, path.route)
            XCTAssertEqual(layers[2].parentID, 2)
            XCTAssertEqual(layers[2].following, item.following)
            XCTAssertEqual(layers[2].origin, .zero)
            layers[2].follow(nil)
            let result = try reopened.publish(layers, title: "Detached", into: root)
            let detached = try EditorSceneCopy(result).scene.layers[2]
            XCTAssertNil(detached.following)
            XCTAssertNil(detached.parentID)
            XCTAssertEqual(detached.origin, old)
            XCTAssertFalse(EditorPathMotion.supports(["origin": ["script":"custom"]]))
            XCTAssertNil(EditorSceneRoute(["path": ["points":[["position":"0 0 0","in":"1 0 0"],["position":"3 4 0"]]]]))
            var invalid = try XCTUnwrap(path.route)
            invalid.points = [.zero]
            XCTAssertThrowsError(try invalid.encoded())
        }
    }

    func testLocalWorkshopPackagesArePrivateAndNeverInheritSubscriptionIDs() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let copy = try EditorSceneCopy(title: "Preview", width: 640, height: 360, background: 0x334466)
            let data = try Data(contentsOf: XCTUnwrap(copy.source.previewURL))
            let package = EditorWorkshop(title: "Review", description: "Test", tags: "Nature, Abstract")
            let inputs: [EditorWorkshop.Source] = [.draft(.init(scene: .example)), .web(try EditorWebProject(), [:]),
                                                  .scene(copy,copy.scene.layers,copy.scene.options)]
            for input in inputs {
                let output = try package.prepare(input, image: data, into: root)
                let content = output.appendingPathComponent("content")
                let project = try ProjectParser().parse(directoryURL: content)
                XCTAssertEqual(project.title, "Review")
                XCTAssertNil(project.workshopID)
                XCTAssertFalse(FileManager.default.fileExists(atPath: content.appendingPathComponent("Source.keira").path))
                let vdf = try String(contentsOf: output.appendingPathComponent("workshop.vdf"), encoding: .utf8)
                XCTAssertTrue(vdf.contains("\"visibility\" \"2\""))
                XCTAssertTrue(vdf.contains("\"publishedfileid\" \"0\""))
                XCTAssertTrue(vdf.contains(content.path))
                let bytes = try Data(contentsOf: output.appendingPathComponent("preview.jpg"))
                let dimensions = try EditorMedia.imageSize(bytes)
                XCTAssertEqual(dimensions.width, 512)
                XCTAssertEqual(dimensions.height, 512)
            }
            var update = package
            update.updateID = "123"
            let vdf = try update.vdf(folder: root, preview: root)
            XCTAssertTrue(vdf.contains("\"publishedfileid\" \"123\""))
            XCTAssertFalse(vdf.contains("visibility"))
            update.updateID = "12/3"
            XCTAssertThrowsError(try update.vdf(folder: root, preview: root))
            update.updateID = ""
            update.title = "Test\" \"malformed"
            XCTAssertThrowsError(try update.vdf(folder: root, preview: root))
        }
    }
}

extension EditorAdvancedAuthoringTests {
    func testPuppetDeformsAnImageAndTextFollowsTheCurveInWebKit() async throws {
        try await requireEditorCanvas()
        let photo = try EditorSceneCopy(title: "White", width: 320, height: 180, background: 0xFFFFFF)
        let data = try Data(contentsOf: XCTUnwrap(photo.source.previewURL))
        let id = UUID()
        var layer = EditorLayer.make(.image)
        layer.asset = id
        var rig = EditorPuppet()
        rig.bones[1].force = 0
        rig.bones[0].set(0, at: 0)
        rig.bones[0].set(160, at: 1)
        layer.puppet = rig
        let project = EditorProject(scene: .init(background: 0, layers: [layer]),
                                    assets: [id.uuidString: .init(kind: .image,bytes: data)])
        let copy = try JSONDecoder().decode(EditorProject.self, from: EditorFiles.encode(project))
        XCTAssertEqual(copy, project)
        let session = EditorSession()
        let canvas = WallpaperEditorCanvas(session: session)
        let coordinator = canvas.makeCoordinator()
        let view = canvas.makePreview(coordinator)
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        defer { WallpaperEditorCanvas.dismantleNSView(view, coordinator: coordinator) }
        for t in [0.0,1.0,0.0] {
            coordinator.sync(view, state: .init(project: copy, selection: nil, position: t, started: nil, simulate: false))
            let read = """
            (()=>{const c=document.querySelector('#scene');
              return c.getContext('2d').getImageData(c.width/2,c.height/2,1,1).data[0];})()
            """
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            var pixel: Int?
            repeat {
                pixel = try? await view.evaluateJavaScript(read) as? Int
                if let pixel, t == 1 ? pixel < 5 : pixel > 245 { break }
                await Task.yield()
            } while ContinuousClock.now < deadline
            try XCTSkipIf(session.renderError.contains("WebGL 2 is unavailable"), "WebKit has no WebGL 2 device.")
            XCTAssertEqual(session.renderError, "")
            XCTAssertEqual(Double(try XCTUnwrap(pixel)), t == 1 ? 0 : 255, accuracy: 5)
        }
        var label = EditorLayer.make(.text)
        label.text = "Wave"
        label.lettering = .init(shape: .wave, scroll: true)
        let graph = try JSONEncoder().encode(EditorScene(layers: [label]))
        let result = try await view.evaluateJavaScript("""
        (()=>{ const p=CanvasRenderingContext2D.prototype, old=p.fillText, glyphs=[];
          p.fillText=function(s,...args){glyphs.push([s,this.getTransform().f]);old.call(this,s,...args);};
          try { window.keiraEditor.update(\(String(decoding: graph, as: UTF8.self)),{},null,0,false,false); }
          finally { p.fillText=old; }
          return glyphs.map(g=>g[0]).join('')==='Wave' && new Set(glyphs.map(g=>g[1])).size>1;
        })()
        """)
        XCTAssertEqual(result as? Bool, true)
    }
}
