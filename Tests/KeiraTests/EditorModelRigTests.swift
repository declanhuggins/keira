import WebKit
import XCTest
@testable import Keira

@MainActor
final class EditorModelRigTests: XCTestCase {
    private typealias Object = [String: Any]

    /// A skinned triangle. The joint is translated one unit at rest, cancelled
    /// by its inverse bind matrix. Its parent animates horizontally.
    private func glb(joint: UInt8 = 0, cycle: Bool = false, times: [Float] = [0,2],
                     interpolation: String = "LINEAR", skinned: Bool = true,
                     leadingDegenerate: Bool = false) throws -> Data {
        var bin = Data(), views = [Object](), accessors = [Object]()
        func add<T>(_ array: [T], type: String, component: Int = 5126, count: Int, normalized: Bool = false) {
            let raw = array.withUnsafeBytes { Data($0) }
            views.append(["buffer":0, "byteOffset":bin.count, "byteLength":raw.count])
            accessors.append(["bufferView":accessors.count, "componentType":component, "type":type,
                              "normalized":normalized, "count":count])
            bin += raw
        }
        var positions: [Float] = [-1,-1,0, 1,-1,0, 0,1,0]
        var weights = [UInt8](repeating:255,count:12)
        if leadingDegenerate {
            positions.insert(contentsOf: [Float](repeating:0,count:9), at:0)
            weights.insert(contentsOf: [255,0,0,0, 255,0,0,0, 255,0,0,0], at:0)
        }
        let vertexCount = positions.count / 3
        add(positions, type:"VEC3", count:vertexCount)
        add(Array(repeating:joint,count:4*vertexCount),type:"VEC4",component:5121,count:vertexCount)
        add(weights,type:"VEC4",component:5121,count:vertexCount,normalized:true)
        add([Float]([1,0,0,0, 0,1,0,0, 0,0,1,0, -1,0,0,1]),type:"MAT4",count:1)
        add(times,type:"SCALAR",count:2)
        let cubic = interpolation == "CUBICSPLINE"
        let keys: [Float] = cubic ? [0,0,0, 0,0,0, 0,0,0, 0,0,0, 2,0,0, 0,0,0] : [0,0,0, 2,0,0]
        add(keys,type:"VEC3",count:cubic ? 6 : 2)
        add([Float]([0,0,0,1, 0,0,1,0]),type:"VEC4",count:2)
        var mesh: Object = ["mesh":0]
        if skinned { mesh["skin"] = 0 }
        let nodes: [Object] = [mesh, ["translation":[1,0,0]], ["children":cycle ? [1,2] : [1]]]
        func clip(_ name: String, path: String, output: Int, curve: String) -> Object {
            let target: Object = ["node":skinned ? 2 : 0, "path":path]
            let sampler: Object = ["input":4,"output":output,"interpolation":curve]
            let channel: Object = ["sampler":0,"target":target]
            return ["name":name, "channels":[channel],"samplers":[sampler]]
        }
        let root: Object = [
            "asset":["version":"2.0"], "buffers":[["byteLength":bin.count]], "bufferViews":views,
            "accessors":accessors, "scene":0, "scenes":[["nodes":[0,2]]], "nodes":nodes,
            "meshes":[["primitives":[["attributes":["POSITION":0, "JOINTS_0":1, "WEIGHTS_0":2]]]]],
            "skins":[["joints":[1], "inverseBindMatrices":3] as Object],
            "animations":[clip("Walk",path:"translation",output:5,curve:interpolation),
                          clip("Turn",path:"rotation",output:6,curve:"LINEAR")]
        ]
        var json = try JSONSerialization.data(withJSONObject: root)
        while json.count % 4 != 0 { json.append(32) }
        let header: [UInt32] = [0x46546c67, 2, UInt32(28+json.count+bin.count), UInt32(json.count), 0x4e4f534a]
        var result = header.withUnsafeBytes { Data($0) }
        result += json
        result += [UInt32(bin.count),0x004e4942].withUnsafeBytes { Data($0) }
        result += bin
        return result
    }

    func testClipImportIncludesBindPoseWeightsAndReopensWithoutGLB() throws {
        try withTemporaryDirectory { root in
            let url = root.appendingPathComponent("walk.glb")
            try glb().write(to: url)
            var project = try EditorMedia.adding(url, to: EditorProject())
            try FileManager.default.removeItem(at: url)
            let rig = try XCTUnwrap(project.assets.values.first?.rig)
            XCTAssertEqual(rig.nodes.map(\.parent),[-1,-1,1])
            XCTAssertEqual(rig.bones.first?.node,2)
            XCTAssertEqual(rig.worldFrame,rig.localFrame)
            XCTAssertEqual(rig.influences.count, 48)
            XCTAssertEqual(rig.clips.map(\.name), ["Walk","Turn"])
            XCTAssertEqual(rig.clips.map(\.duration), [2,2])
            XCTAssertEqual(project.scene.layers[0].modelMotion?.clip,0)
            XCTAssertEqual(project.scene.layers[0].speed,0)
            project.scene.layers[0].modelMotion = EditorModelMotion(clip:1,rate:-2,offset:0.5,mode:.alternate)
            let output = try EditorFiles.export(project, preview:nil, into:root)
            XCTAssertEqual(try EditorFiles.load(output.appendingPathComponent("Source.keira")),project)
            project.scene.layers[0].motionSettings.clip = 2
            XCTAssertThrowsError(try project.validate())
        }
    }

    func testDegenerateFaceDropsOnlyItsOwnSkinWeights() throws {
        let clean = try EditorMesh.glbAsset(glb())
        let mixed = try EditorMesh.glbAsset(glb(leadingDegenerate:true))
        XCTAssertEqual(mixed.bytes,clean.bytes)
        let rig = try XCTUnwrap(mixed.rig)
        XCTAssertEqual(rig.influences,clean.rig?.influences)
        try rig.validate(vertices:3)
    }

    func testMalformedRigAndInvalidDraftReferencesFailClosed() throws {
        XCTAssertThrowsError(try EditorMesh.glbAsset(glb(joint:1)))
        XCTAssertThrowsError(try EditorMesh.glbAsset(glb(cycle:true)))
        XCTAssertThrowsError(try EditorMesh.glbAsset(glb(times:[0,0])))
        XCTAssertThrowsError(try EditorMesh.glbAsset(glb(times:[0,.infinity])))
        XCTAssertThrowsError(try EditorMesh.glbAsset(glb(interpolation:"OTHER")))
        var rig = try XCTUnwrap(EditorMesh.glbAsset(glb()).rig)
        rig.influences[0] = 1
        XCTAssertThrowsError(try rig.validate(vertices:3))
        rig.influences[0] = 0
        rig.nodes[1].parent = 2
        XCTAssertThrowsError(try rig.validate(vertices:3))
        let rigid = try XCTUnwrap(EditorMesh.glbAsset(glb(interpolation:"STEP",skinned:false)).rig)
        XCTAssertEqual(rigid.clips[0].tracks[0].interpolation,.step)
        XCTAssertEqual(rigid.bones[0].node,0)
    }

    func testWebGLMovesSkinnedTriangleAndRestoresRestPose() async throws {
        try await requireEditorCanvas()
        let session = EditorSession()
        session.newDocument()
        let canvas = WallpaperEditorCanvas(session:session)
        let coordinator = canvas.makeCoordinator()
        let view = canvas.makePreview(coordinator)
        view.frame = CGRect(x:0,y:0,width:320,height:180)
        defer { WallpaperEditorCanvas.dismantleNSView(view, coordinator:coordinator) }
        let id = UUID()
        var layer = EditorLayer.make(.model)
        layer.color = 0x00ff00
        layer.speed = 0
        layer.asset = id
        layer.modelMotion = EditorModelMotion()
        let asset = try EditorMesh.glbAsset(glb(interpolation:"CUBICSPLINE"))
        func apply(_ time: Double, green: Bool) async throws {
            session.seek(time)
            let scene = EditorScene(duration:2,background:0xFF0000,layers:[layer])
            let project = EditorProject(scene:scene, assets:[id.uuidString:asset])
            coordinator.sync(view,state:.init(project:project,selection:nil,position:time,started:nil,simulate:false))
            let deadline = ContinuousClock.now.advanced(by:.seconds(6))
            let sample = """
              (()=>{const c=document.querySelector('#scene');
              return Array.from(c.getContext('2d').getImageData(c.width/2,c.height/2,1,1).data);})()
              """
            var pixel = [Int]()
            while ContinuousClock.now < deadline {
                if let measured = try? await view.evaluateJavaScript(sample) as? [Int], measured.count == 4 {
                    pixel = measured
                    if green ? pixel[1] > pixel[0] : pixel[0] > pixel[1] { return }
                }
                if !session.renderError.isEmpty { break }
                await Task.yield()
            }
            try XCTSkipIf(session.renderError.contains("WebGL 2 is unavailable"),"No WebGL 2 device")
            XCTFail("Expected \(green ? "green triangle" : "red backdrop") at \(time), got \(pixel). \(session.renderError)")
        }
        try await apply(0,green:true)
        try await apply(0.65,green:false)
        layer.motionSettings.clip = -1
        try await apply(0.65,green:true)
    }
}
