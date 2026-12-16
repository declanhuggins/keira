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
