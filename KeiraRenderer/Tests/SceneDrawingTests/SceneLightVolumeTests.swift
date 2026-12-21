// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneLightVolumeTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let size = CGSize(width: 80, height: 60)
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let point: Object = ["light": "lpoint", "origin": "25 20 10", "color": "1 0 0", "radius": 16,
                                 "castvolumetrics": true, "density": 0.5, "volumetricsscattering": 0.75,
                                 "volumetricsexponent": 1]
    private let plate: Object = ["image": "black.png", "size": "80 60"]

    override func setUpWithError() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let image = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try context.writePNGRepresentation(of: image, to: directory.appendingPathComponent("black.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func scene(_ objects: [Object], enabled: Bool = true, scripts: Bool = false,
                       zoom: Double = 1, overrideFov: Double? = nil) throws -> SceneComposition {
        var general: Object = ["orthogonalprojection": ["width": 80, "height": 60],
                               "ambientcolor": "0 0 0", "zoom": zoom]
        general["perspectiveoverridefov"] = overrideFov
        let root: Object = ["general": general, "objects": objects, "camera": ["eye": "0 0 1", "up": "0 1 0"]]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: root).write(to: url)
        return try SceneComposition(archive: SceneArchive(manifestURL: url), sceneScriptEnabled: scripts,
                                    volumetrics: enabled)
    }

    private func pixel(_ scene: SceneComposition, _ x: Int = 25, _ y: Int = 20, time: Double = 0) throws -> [UInt8] {
        let image = try scene.frame(at: time, size: size, pointer: nil)
        var sample = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &sample, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return sample
    }

    func testExportedPointVolumeCoversUnlitArtworkAndTheClearPlaneOnlyOnce() throws {
        try requireMeshOutput()
        let volume = try scene([point])
        let center = try pixel(volume)
        XCTAssertGreaterThan(center[0], 55)
        XCTAssertLessThan(center[0], 110)
        XCTAssertEqual(Array(center.dropFirst()), [0, 0, 255])
        XCTAssertEqual(try pixel(volume, 25, 40), [0, 0, 0, 255])
        XCTAssertEqual(try pixel(scene([plate, point])), center)
        var lit = plate
        lit["lighting"] = true
        // Two transparent black layers have no diffuse color. A per-mesh
        // scatter term would erroneously add light again on their coverage.
        lit["alpha"] = 0.5
        XCTAssertEqual(try pixel(scene([plate, lit, lit, point]))[0], center[0], accuracy: 3)
        XCTAssertEqual(try pixel(scene([plate, point], enabled: false)), [0, 0, 0, 255])
    }

    func testVolumeSwitchVisibilityRangeAndFalloff() throws {
        for (key, value) in [("castvolumetrics", false as Any), ("visible", false), ("density", 0),
                             ("volumetricsscattering", 0), ("origin", "25 20 -17")] {
            var muted = point
            muted[key] = value
            XCTAssertEqual(try pixel(scene([plate, muted])), [0, 0, 0, 255], key)
        }
        var saved = point
        saved.removeValue(forKey: "castvolumetrics")
        XCTAssertEqual(try pixel(scene([plate, saved])), [0, 0, 0, 255])
        let normal = try pixel(scene([plate, point]), 34, 20)
        var tight = point
        tight["volumetricsexponent"] = 4
        XCTAssertGreaterThan(normal[0], try pixel(scene([plate, tight]), 34, 20)[0] + 10)
    }

    func testLightOnlySceneNeedsAVisibleSourceWithinTheNormalLightBudget() throws {
        var hidden = point
        hidden["visible"] = false
        XCTAssertThrowsError(try scene([hidden]))
        XCTAssertThrowsError(try scene([point], enabled: false))
        var dark = point
        dark["density"] = 0
        XCTAssertThrowsError(try pixel(scene([dark])))
        var behind = point
        behind["origin"] = "25 20 -17"
        XCTAssertThrowsError(try pixel(scene([behind])))
        XCTAssertThrowsError(try scene(Array(repeating: point, count: 17)))
        let red = try pixel(scene([point]))[0]
        let two = try pixel(scene([point, point]))
        XCTAssertEqual(Int(two[0]), 2 * Int(red), accuracy: 1)
        XCTAssertEqual(two[3], 255)
    }

    func testSpotFollowsParentRotationAndUsesOrderedCones() throws {
        let parent: Object = ["group": true, "id": 42, "origin": "40 30 0", "angles": "0 0 1.5707963"]
        func spot(_ inner: Int, _ outer: Int) throws -> SceneComposition {
            let spot: Object = ["light": "lspot", "origin": "0 0 20", "radius": 40, "parent": 42,
                                "castvolumetrics": true, "density": 2, "innercone": inner, "outercone": outer]
            return try scene([plate, spot, parent])
        }
        let soft = try spot(15, 38)
        XCTAssertGreaterThan(try pixel(soft, 40, 43)[0], 15)
        XCTAssertEqual(try pixel(soft, 53, 30)[0], 0)
        XCTAssertEqual(try pixel(soft, 40, 12)[0], 0)
        XCTAssertEqual(try pixel(soft, 46, 43), try pixel(spot(38, 15), 46, 43))
        let hard = try spot(30, 30)
        XCTAssertGreaterThan(try pixel(hard, 40, 43)[0], 15)
        XCTAssertEqual(try pixel(hard, 50, 43)[0], 0)
    }

    func testBoundVolumePropertyCanTurnOnAfterFirstFrame() throws {
        var lamp = point
        lamp["castvolumetrics"] = ["value": false, "script": "export function update(value) { return engine.runtime >= 1; }"]
        let dynamic = try scene([lamp], scripts: true)
        XCTAssertFalse(dynamic.isStatic)
        XCTAssertEqual(try pixel(dynamic)[0], 0)
        XCTAssertGreaterThan(try pixel(dynamic, time: 1)[0], 55)
    }

    private func litPlate() throws -> Object {
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try context.writePNGRepresentation(of: white, to: directory.appendingPathComponent("white.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        return ["image": "white.png", "size": "80 60", "lighting": true]
    }

    func testZoomedCenteredTubeMatchesExplicitEndpoints() throws {
        try requireMeshOutput()
        let lit = try litPlate()
        let centered: Object = ["light": "ltube", "origin": "40 30 2", "size": "20 4", "radius": 5]
        let explicit: Object = ["light": "ltube", "origin": "30 30 2", "controlpoint": "20 0 0", "radius": 5]
        let tube = try scene([lit, centered], zoom: 2)
        let reference = try scene([lit, explicit], zoom: 2)
        // The endpoints at 30 and 50 project to 20 and 60. Sample just
        // inside and just outside both ends to catch shifts at either side.
        for x in [10, 20, 59, 69] {
            let value = try pixel(tube, x, 30)
            XCTAssertEqual(value, try pixel(reference, x, 30), "x = \(x)")
            if x == 20 || x == 59 { XCTAssertGreaterThan(value[0], 10) }
            else { XCTAssertEqual(value[0], 0) }
        }
    }

    func testCameraZoomPreservesSceneSpaceLightReach() throws {
        try requireMeshOutput()
        let lit = try litPlate()
        // Measure identical scene coordinates at two magnifications. With a
        // fixed screen radius, the zoomed pixel would fall outside the light.
        for scatter in [true, false] {
            var lamp = point
            lamp["origin"] = "40 30 5"
            lamp["castvolumetrics"] = scatter
            let layers = [scatter ? plate : lit, lamp]
            let base = try pixel(scene(layers), 46, 30)
            let enlarged = try pixel(scene(layers, zoom: 3), 59, 31)
            XCTAssertGreaterThan(base[0], 20)
            XCTAssertEqual(Int(enlarged[0]), Int(base[0]), accuracy: 2)
        }
    }

    private func blackMaterial(_ shader: String, parameters: Object = [:]) throws -> Object {
        let pass: Object = ["shader": shader, "textures": ["black.png"],
                            "combos": ["LIGHTING": 1], "constantshadervalues": parameters]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: directory.appendingPathComponent("lit.json"))
        return ["image": "lit.json", "size": "80 60"]
    }

    func testGrazingLightUsesDirectSchlickGGXMasking() throws {
        try requireMeshOutput()
        let layer = try blackMaterial("genericimage4")
        // The 7:24:25 triangle gives N.L = 0.28, N.H = 0.8. With the
        // default 0.7 roughness, the isolated specular term gives 98.78/255
        // in display space, or 32/255 on the linear mesh attachment.
        let light: Object = ["light": "lpoint", "origin": "64.5 30.5 7", "intensity": 256,
                             "radius": 50, "exponent": 0]
        let frame = try scene([layer, light], overrideFov: 90)
        XCTAssertEqual(Int(try pixel(frame, 40, 30)[0]), 32, accuracy: 1)
    }

    func testLegacyImagePointAttenuationAndMaterialDefaults() throws {
        try requireMeshOutput()
        func sample(_ height: Double, parameters: Object = [:]) throws -> Int {
            let layer = try blackMaterial("genericimage2", parameters: parameters)
            let point: Object = ["light": "point", "origin": "20.5 30.5 \(height)", "radius": 40]
            return Int(try pixel(scene([layer, point]), 20, 30)[0])
        }
        let half = try sample(20)
        XCTAssertEqual(half, try sample(20, parameters: ["metallic": 0.5, "roughness": 0.5]))
        // Values of 23/255 and 103/255 in display space, sampled in linear.
        XCTAssertEqual(half, 2, accuracy: 1)
        XCTAssertEqual(try sample(10), 35, accuracy: 2)
        XCTAssertEqual(try sample(40), 0)
        XCTAssertEqual(try sample(20, parameters: ["metallic": 1]), 0)
    }

    func testOnlyTheFourLightMaterialLimitsPointInputs() throws {
        try requireMeshOutput()
        let dim: Object = ["light": "point", "origin": "40.5 30.5 10", "radius": 20, "intensity": 0.1]
        let fifth: Object = ["light": "point", "origin": "40.5 30.5 10", "radius": 20, "intensity": 32]
        let four = Array(repeating: dim, count: 4)
        for shader in ["genericimage2", "genericimage3", "genericimage4"] {
            let layer = try blackMaterial(shader)
            let first = try pixel(scene([layer] + four), 40, 30)
            let more = try pixel(scene([layer] + four + [fifth]), 40, 30)
            if shader == "genericimage2" {
                XCTAssertGreaterThan(first[0], 0)
                XCTAssertEqual(more, first)
            } else {
                XCTAssertGreaterThan(more[0], first[0])
            }
        }
    }

    func testGenericImage3LocalLightsReachBeyondTheirReferenceRadius() throws {
        try requireMeshOutput()
        func sample(_ kind: String, height: Int, intensity: Double, shader: String = "genericimage3") throws -> Int {
            let layer = try blackMaterial(shader)
            var lamp: Object = ["light": kind, "origin": "20.5 30.5 \(height)",
                                "intensity": intensity, "radius": 15, "exponent": 2]
            if kind == "ltube" {
                lamp["origin"] = "10.5 30.5 \(height)"
                lamp["controlpoint"] = "20 0 0"
            }
            return Int(try pixel(scene([layer, lamp]), 20, 30)[0])
        }
        // On the orthographic viewing axis, a black dielectric isolates
        // the specular lobe. Doubling distance needs four times the light.
        let reference = try sample("lpoint", height: 15, intensity: 32)
        XCTAssertEqual(reference, 38, accuracy: 2)
        for kind in ["lpoint", "spot", "ltube"] {
            XCTAssertEqual(try sample(kind, height: 30, intensity: 128), reference, accuracy: 1, kind)
        }
        for shader in ["genericimage2", "genericimage4"] {
            XCTAssertEqual(try sample("lpoint", height: 30, intensity: 128, shader: shader), 0, shader)
        }
    }

    func testOrthographicDirectionalHighlightUsesParallelViewRays() throws {
        try requireMeshOutput()
        let layer = try blackMaterial("genericimage4", parameters: ["roughness": 0.25])
        let sun: Object = ["light": "directional", "intensity": 1]
        let frame = try scene([layer, sun], overrideFov: 90)
        let center = try pixel(frame, 40, 30)
        XCTAssertGreaterThan(center[0], 50)
        XCTAssertEqual(try pixel(frame, 3, 3), center)
        XCTAssertLessThan(try pixel(scene([layer, sun]), 3, 3)[0], center[0])
    }

    func testControllerCanRevealAndMoveAnInitiallyDormantVolume() throws {
        var lamp = point
        lamp["name"] = "Lamp"
        lamp.removeValue(forKey: "castvolumetrics")
        var controller = plate
        controller["alpha"] = ["value": 1, "script": """
            export function update(value) {
                const lamp = thisScene.getLayer('Lamp');
                lamp.castvolumetrics = engine.runtime > 0;
                lamp.origin = new Vec3(55, 20, 10);
                return value;
            }
            """]
        let dynamic = try scene([lamp, controller], scripts: true)
        XCTAssertEqual(try pixel(dynamic, 55, 20)[0], 0)
        XCTAssertGreaterThan(try pixel(dynamic, 55, 20, time: 1)[0], 55)
        XCTAssertEqual(try pixel(dynamic, time: 2)[0], 0)
    }

    func testNativeShadowSwitchAndTubeEndpointLayouts() throws {
        func sample(_ light: Object, shadows: Bool = true) throws -> MeshLight {
            let quality = SceneQuality(postProcessing: true, shadows: shadows, reflections: false,
                                       volumetrics: true, instancedParticles: false)
            return try SceneLight(light, bindings: Bindings([:])).sample(time: 0, position: SIMD3(40, 30, 10),
                angles: .zero, color: .white, scale: 2, quality: quality)
        }
        let sun: Object = ["light": "ldirectional", "castshadow": true]
        XCTAssertGreaterThan(try sample(sun).effects.x, 0)
        XCTAssertEqual(try sample(sun, shadows: false).effects.x, 0)
        let tube = try sample(["light": "ltube", "size": "20 4"])
        XCTAssertEqual(tube.positionAndKind.x, 40)
        XCTAssertEqual(tube.falloffAndScale.w, 0.5)
        XCTAssertEqual(tube.directionAndCone.x, 40)
        let control = try sample(["light": "ltube", "size": "20 4", "controlpoint": "10 5 2"])
        XCTAssertEqual(control.positionAndKind.x, 40)
        XCTAssertEqual(control.falloffAndScale.w, 0)
        XCTAssertEqual(control.directionAndCone.x, 20)
        XCTAssertEqual(control.directionAndCone.y, 10)
        XCTAssertEqual(control.directionAndCone.z, 4)
    }
}
