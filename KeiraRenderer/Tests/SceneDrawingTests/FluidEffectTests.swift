// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class FluidEffectTests: XCTestCase {
    private let area = CGRect(x: 0, y: 0, width: 96, height: 64)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let pointer = CGPoint(x: 0.3, y: 0.65)

    private func assets() throws -> SceneResources {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let entry = folder.appending(path: "scene.json")
        try Data("{}".utf8).write(to: entry)
        for (name, color, bounds) in [("paint", CIColor.white, area), ("free", .black, area),
                                      ("big", .black, CGRect(x: 0, y: 0, width: 257, height: 2))] {
            let image = CIImage(color: color).cropped(to: bounds)
            try context.writePNGRepresentation(of: image, to: folder.appending(path: name + ".png"),
                                               format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        return try SceneResources(SceneArchive(manifestURL: entry))
    }

    private func passes(mask: String = "free.png", influence: Double = 1, strength: Double = 0) -> [Object] {
        let emitter: Object = ["emitterPos0": "0.3 0.35", "emitterAngle0": 0, "emitterSpeed0": 24]
        func stage(_ values: Object, texture: String? = nil) -> Object {
            var pass: Object = ["constantshadervalues": emitter.merging(values) { $1 }]
            if let texture { pass["textures"] = [NSNull(), NSNull(), NSNull(), texture] as [Any] }
            return pass
        }
        var result = Array(repeating: Object(), count: 18)
        result[1] = stage(["curl": 4, "cursorinfluence": influence, "emitterSize0": 0.035, "emitterSpeed0": 60])
        result[3] = stage(["pressure": 0.5])
        result[14] = stage(["dissipation": 0.5, "forcedirection": 0, "forcestrength": strength,
                            "lifetime": 1, "viscosityfactor": 0.2], texture: mask)
        result[15] = stage(["dissipation": 0.5, "dissipationfactor": 1, "emitterSize0": 0.035, "lifetime": 1])
        result[15]["combos"] = ["DYE": 1]
        result[16] = stage(["depth": 0])
        result[17] = stage(["brightness": 1, "feather": 1, "hue": 0, "opacity": 1], texture: "paint.png")
        return result
    }

    private func make(_ passes: [Object], resources: SceneResources, path: String = FluidEffect.path) throws -> LayerEffect {
        let spec: Object = ["file": path, "passes": passes]
        let effect = try LayerEffect(spec, bindings: Bindings([:]), resources: resources)
        return try XCTUnwrap(effect)
    }

    private func frame(_ effect: LayerEffect, time: Double, cursor: CGPoint? = nil) throws -> [UInt8] {
        let source = CIImage(color: .black).cropped(to: area)
        let result = try effect.apply(to: source, time: time, canvas: source, pointer: cursor ?? pointer)
        XCTAssertEqual(result.extent, area)
        var bytes = [UInt8](repeating: 0, count: 96 * 64 * 4)
        context.render(result, toBitmap: &bytes, rowBytes: 96 * 4, bounds: area, format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }

    func testProjectedDyeTravelsAndSeekingHasBoundedRepeatableWarmup() throws {
        let effect = try make(passes(), resources: assets())
        XCTAssertEqual(effect.passCount, 18)
        XCTAssertEqual(effect.fragmentCount, 1)
        XCTAssertFalse(effect.isStatic)
        let initial = try frame(effect, time: 0)
        let next = try frame(effect, time: 0.2)
        XCTAssertNotEqual(initial, next)
        XCTAssertEqual(try frame(effect, time: 0.2), next)
        // The emitter is above center and points right. A stationary patch
        // with only an opacity animation would have a fixed center of mass.
        func centroid(_ pixels: [UInt8]) -> CGPoint {
            var x = 0, y = 0, energy = 0
            for i in 0..<(96 * 64) {
                let red = Int(pixels[4 * i])
                x += (i % 96) * red
                y += (i / 96) * red
                energy += red
            }
            XCTAssertGreaterThan(energy, 0)
            return CGPoint(x: Double(x) / Double(energy), y: Double(y) / Double(energy))
        }
        let first = centroid(initial), moved = centroid(next)
        XCTAssertEqual(first.x, 29, accuracy: 1)
        XCTAssertEqual(first.y, 22, accuracy: 1)
        XCTAssertGreaterThan(moved.x, first.x + 0.5)
        XCTAssertEqual(try frame(effect, time: 0), initial)
        let distant = try frame(effect, time: 1e10)
        XCTAssertEqual(try frame(effect, time: 0), initial)
        XCTAssertEqual(try frame(effect, time: 1e10), distant)
    }

    func testObstacleStopsInjectionAndCursorForceMovesTheDye() throws {
        let resources = try assets()
        let blocked = try make(passes(mask: "paint.png"), resources: resources)
        let closed = try frame(blocked, time: 0.2)
        XCTAssertTrue(stride(from: 0, to: closed.count, by: 4).allSatisfy { closed[$0] == 0 && closed[$0 + 3] == 255 })
        let effect = try make(passes(), resources: resources)
        let disabled = try make(passes(influence: 0), resources: resources)
        let forced = try make(passes(influence: 0, strength: 300), resources: resources)
        for scene in [effect, disabled, forced] { _ = try frame(scene, time: 0) }
        let end = CGPoint(x: 0.31, y: 0.7)
        let free = try frame(disabled, time: 0.1, cursor: end)
        XCTAssertNotEqual(try frame(effect, time: 0.1, cursor: end), free)
        XCTAssertNotEqual(try frame(forced, time: 0.1, cursor: end), free)
    }

    private func linePasses(end: String = "0.75 0.75", angle: Double = 0, force: Double = 1200) throws -> [Object] {
        var result = passes()
        for slot in [1, 3, 14, 15, 16, 17] {
            var values = try XCTUnwrap(result[slot]["constantshadervalues"] as? Object)
            if slot != 1 {
                values["emitterAngle0"] = nil
                values["emitterSpeed0"] = nil
            }
            values["lineEmitterPosA0"] = "0.25 0.75"
            values["lineEmitterPosB0"] = end
            values["lineEmitterAngle0"] = angle
            values["lineEmitterSize0"] = 0.02
            values["lineEmitterSpeed0"] = force
            if slot == 14 { values["viscosityfactor"] = 3 }
            result[slot]["constantshadervalues"] = values
            result[slot]["textures"] = nil
        }
        for slot in [1, 14, 15] {
            var combos = ["LINEEMITTER": 1, "POINTEMITTER": 0]
            if slot == 15 { combos["DYE"] = 1 }
            result[slot]["combos"] = combos
        }
        result[17]["combos"] = ["BLENDMODE": 0]
        return result
    }

    func testLineEmitterCoversFiniteSegmentAndAdvectsAlongNormal() throws {
        let resources = try assets()
        let up = try make(linePasses(), resources: resources)
        let down = try make(linePasses(angle: .pi), resources: resources)
        let initial = try frame(up, time: 0)
        func red(_ x: Int, _ y: Int) -> UInt8 { initial[4 * (96 * y + x)] }
        for x in [26, 48, 70] { XCTAssertGreaterThan(red(x, 47), 200) }
        for x in [8, 88] { XCTAssertEqual(red(x, 47), 0) }
        let forward = try frame(up, time: 0.2), reverse = try frame(down, time: 0.2)
        XCTAssertNotEqual(initial, forward)
        func centerY(_ pixels: [UInt8]) -> Double {
            var sum = 0, mass = 0
            for i in 0..<(96 * 64) {
                let red = Int(pixels[4 * i])
                sum += (i / 96) * red
                mass += red
            }
            XCTAssertGreaterThan(mass, 0)
            return Double(sum) / Double(max(1, mass))
        }
        XCTAssertLessThan(centerY(forward), centerY(reverse) - 1)
        XCTAssertEqual(try frame(up, time: 0), initial)
    }

    func testLineEmitterRejectsMixedLayoutsInvalidAndInconsistentSegments() throws {
        let resources = try assets()
        for invalid in try [linePasses(end: "0.25 0.75"), linePasses(end: "-1 0.5"),
                            linePasses(force: 2049), linePasses(angle: .infinity)] {
            XCTAssertThrowsError(try make(invalid, resources: resources))
        }
        let original = try linePasses()
        var bad = original
        bad[3] = try linePasses(force: 42)[3]
        XCTAssertThrowsError(try make(bad, resources: resources))
        bad = original
        bad[1]["combos"] = ["LINEEMITTER": 1, "POINTEMITTER": 1]
        XCTAssertThrowsError(try make(bad, resources: resources))
        bad = original
        bad[14]["textures"] = passes()[14]["textures"]
        XCTAssertThrowsError(try make(bad, resources: resources))
        bad = original
        bad[17]["combos"] = ["BLENDMODE": 2]
        XCTAssertThrowsError(try make(bad, resources: resources))
    }

    func testUnknownStageCommandsAndUnboundedInputsAreRejected() throws {
        let resources = try assets()
        let original = passes()
        for bad in [Array(original.dropLast()), original + [Object()], passes(mask: "_rt_back"),
                    passes(mask: "big.png"), passes(influence: 100), passes(strength: 1e7)] {
            XCTAssertThrowsError(try make(bad, resources: resources))
        }
        for (i, field, value) in [(4, "command", "copy"), (8, "target", "other"), (1, "shader", "not-a-kernel")] {
            var bad = original
            bad[i][field] = value
            XCTAssertThrowsError(try make(bad, resources: resources))
        }
        var bad = original
        bad[15]["combos"] = ["DYE": 0]
        XCTAssertThrowsError(try make(bad, resources: resources))
        bad = original
        bad[17]["constantshadervalues"] = ["opacity": 0]
        XCTAssertThrowsError(try make(bad, resources: resources))
        XCTAssertThrowsError(try make(original, resources: resources, path: "effects/motionblur/effect.json"))
        let valid = try make(original, resources: resources)
        XCTAssertThrowsError(try frame(valid, time: .infinity))
        let large = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 8192, height: 8192))
        XCTAssertThrowsError(try valid.apply(to: large, time: 0, canvas: large))
    }
}
