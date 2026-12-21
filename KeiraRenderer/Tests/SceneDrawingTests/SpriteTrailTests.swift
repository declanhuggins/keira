// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SpriteTrailTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    func testTrailUsesVelocityAndLimitsLengthAlongMotion() throws {
        let bindings = try Bindings([:])
        let trail = try SpriteTrail(["length": 0.1, "minlength": 1, "maxlength": 4], bindings: bindings)
        XCTAssertEqual(trail.stretch(at: 0), 1)
        XCTAssertEqual(trail.stretch(at: 15), 1.5)
        XCTAssertEqual(trail.stretch(at: 80), 4)
        XCTAssertThrowsError(try SpriteTrail(["length": -1], bindings: bindings))
        XCTAssertThrowsError(try SpriteTrail(["minlength": 4, "maxlength": 3], bindings: bindings))
        let system = try fixture(renderer: ["name": "spritetrail", "length": 1, "maxlength": 4], speed: 12)
        let pixels = try render(system, time: 1)
        XCTAssertEqual(red(pixels, 64, 40), 255)
        XCTAssertEqual(red(pixels, 52, 50), 0)
        XCTAssertEqual(red(pixels, 70, 40), 0)
    }

    func testControlPointForceInLocalCoordinatesAndAfterSeeking() throws {
        let system = try fixture(renderer: ["name": "sprite"], attraction: 32)
        let reference = try render(system, time: 1, pointer: CGPoint(x: 60, y: 40))
        XCTAssertEqual(red(reference, 52, 40), 255)
        XCTAssertEqual(red(reference, 40, 40), 0)
        let absent = try render(system, time: 1)
        XCTAssertEqual(red(absent, 40, 40), 255)
        XCTAssertEqual(absent, try render(system, time: 1, pointer: CGPoint(x: 200, y: 40)))
        _ = try render(system, time: 0.5, pointer: CGPoint(x: 22, y: 40))
        XCTAssertEqual(try render(system, time: 1, pointer: CGPoint(x: 60, y: 40)), reference)
    }

    func testBatchedBurstPreservesBallisticMotionAndTrailSpin() throws {
        let system = try fixture(renderer: ["name": "spritetrail", "length": 1, "maxlength": 4],
                                 speed: 12, rise: 16, drag: 0.25, spin: 31, count: 9)
        let source = system.material.texture.first
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 160)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        let transform = CGAffineTransform(translationX: 80, y: 80).rotated(by: 0.25).scaledBy(x: -1, y: 1.2)
        let travel = (1 - exp(-0.25)) / 0.25
        let expected = transform.translatedBy(x: 12 * travel, y: 16 * travel)
            .rotated(by: 31 * .pi / 180 + atan2(-12, 16))
            .scaledBy(x: 1, y: 4)
            .translatedBy(x: -4, y: -4)
        let batch = SpriteBatch(bounds)
        XCTAssertTrue(try system.draw(source, time: 1, transform: transform, blend: .normal,
                                      canvas: &canvas, batch: batch))
        XCTAssertEqual(batch.instances.count, 9)
        XCTAssertEqual(batch.runs.count, 1)
        for sprite in batch.instances {
            XCTAssertEqual(sprite.axes.x, Float(8 * expected.a), accuracy: 1e-5)
            XCTAssertEqual(sprite.axes.y, Float(8 * expected.b), accuracy: 1e-5)
            XCTAssertEqual(sprite.axes.z, Float(8 * expected.c), accuracy: 1e-5)
            XCTAssertEqual(sprite.axes.w, Float(8 * expected.d), accuracy: 1e-5)
            XCTAssertEqual(sprite.placement.x, Float(expected.tx), accuracy: 1e-5)
            XCTAssertEqual(sprite.placement.y, Float(expected.ty), accuracy: 1e-5)
        }
        XCTAssertFalse(try system.draw(source, time: 1, transform: transform.translatedBy(x: 500, y: 0),
                                       blend: .normal, canvas: &canvas, batch: batch))
        XCTAssertEqual(batch.instances.count, 9)
    }

    func testBurstCacheRecomputesWindAppearanceAndFrameBudgets() throws {
        let system = try fixture(renderer: ["name": "spritetrail", "length": 0.2, "maxlength": 4],
                                 speed: 12, rise: 16, drag: 0.25, spin: 31, count: 512, spray: true)
        let source = system.material.texture.first
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 300)
        let cache = ParticleBursts()
        func sample(_ time: Double, instance: UInt64, cache: ParticleBursts?,
                    budget: ParticleFrameBudget = ParticleFrameBudget()) throws -> [SpriteBatch.Instance] {
            var canvas = CIImage(color: .black).cropped(to: bounds)
            let batch = SpriteBatch(bounds, budget: budget)
            batch.bursts = cache
            let appearance = ParticleAppearance(size: 1 + time / 4, opacity: 0.4,
                                                tint: Vector(time / 3, 1, 0.5, 1))
            _ = try system.draw(source, time: time, transform: CGAffineTransform(translationX: 120, y: 120),
                                blend: .normal, canvas: &canvas, wind: CGSize(width: 10 * time, height: -4),
                                budget: budget, batch: batch, instance: instance, inherited: appearance)
            return batch.instances
        }
        let first = try sample(0.1, instance: 1, cache: cache)
        XCTAssertEqual(first.count, 512)
        XCTAssertEqual(cache.count, 512)
        let other = try sample(0.1, instance: 2, cache: cache)
        XCTAssertNotEqual(first.first?.placement, other.first?.placement)
        XCTAssertEqual(cache.count, 1024)
        for time in [1.9, 0.35, 0.1, 0.0, 2.5] {
            let warm = try sample(time, instance: 1, cache: cache)
            let cold = try sample(time, instance: 1, cache: nil)
            XCTAssertEqual(warm.count, cold.count)
            for (a, b) in zip(warm, cold) {
                XCTAssertEqual(a.axes, b.axes)
                XCTAssertEqual(a.placement, b.placement)
                XCTAssertEqual(a.color, b.color)
            }
        }
        XCTAssertEqual(cache.count, 1024)
        let exhausted = ParticleFrameBudget()
        try exhausted.simulate(65_536, work: 1)
        XCTAssertThrowsError(try sample(0.1, instance: 1, cache: cache, budget: exhausted))
        let noPixels = ParticleFrameBudget()
        try noPixels.draw(area: 134_217_728, startsRun: false)
        XCTAssertThrowsError(try sample(0.1, instance: 1, cache: cache, budget: noPixels))
    }

    func testAttractionRemembersDifferentPathsEndingAtTheSamePoint() throws {
        let left = try fixture(renderer: ["name": "sprite"], attraction: 40)
        let right = try fixture(renderer: ["name": "sprite"], attraction: 40)
        for frame in 0..<5 {
            let time = Double(frame) * 0.2
            _ = try render(left, time: time, pointer: CGPoint(x: 20, y: 40))
            _ = try render(right, time: time, pointer: CGPoint(x: 60, y: 40))
        }
        let end = CGPoint(x: 40, y: 40)
        let a = try render(left, time: 1, pointer: end)
        let b = try render(right, time: 1, pointer: end)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(try render(left, time: 1, pointer: end), a)
        XCTAssertEqual(try render(left, time: 0.1, pointer: end), try render(right, time: 0.1, pointer: end))
    }

    func testPointerRepulsionSurvivesCursorHistoryEvictionWithoutRewritingFlight() throws {
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 160)
        let transform = CGAffineTransform(translationX: 300, y: 80)
        func trajectory(stride step: Int) throws -> [Double] {
            let system = try fixture(renderer: ["name": "sprite"], drag: 0.5, attraction: -200)
            return try stride(from: 0, through: 330, by: step).map { tick in
                let cursor = CGPoint(x: (40...56).contains(tick) ? 320 : 550, y: 80)
                var canvas = CIImage(color: .black).cropped(to: bounds)
                let batch = SpriteBatch(bounds)
                _ = try system.draw(system.material.texture.first, time: Double(tick) / 120,
                                    transform: transform, blend: .normal, canvas: &canvas,
                                    pointer: cursor, batch: batch)
                return Double(try XCTUnwrap(batch.instances.first).placement.x)
            }
        }
        // The cursor entered briefly, then left. The same birth is still
        // moving away when those observations leave the 256-sample window.
        let high = try trajectory(stride: 1)
        let low = try trajectory(stride: 2)
        XCTAssertLessThan(high[330], high[0] - 10)
        XCTAssertLessThan(high[330], high[300])
        XCTAssertLessThan(zip(high, high.dropFirst()).map { abs($0 - $1) }.max() ?? 1, 0.5)
        XCTAssertEqual(low[165], high[330], accuracy: 1)
    }

    func testForceHistoryRejectsReusedSlotsAndSeeks() throws {
        let history = ParticleForceHistory()
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
        let sample = ParticleForceHistory.Motion(birth: 0, age: 1, point: .zero, velocity: .zero)
        try history.begin(.zero, at: 1, lifetime: 2, bounds: bounds)
        history.remember(sample, for: 0)
        try history.begin(.zero, at: 1.1, lifetime: 2, bounds: bounds)
        XCTAssertNotNil(history.motion(for: 0, birth: 0))
        XCTAssertNil(history.motion(for: 0, birth: 1))
        history.remember(sample, for: 0)
        try history.begin(.zero, at: 1, lifetime: 2, bounds: bounds)
        XCTAssertNil(history.motion(for: 0, birth: 0))
        history.remember(sample, for: 0)
        try history.begin(.zero, at: 1.5, lifetime: 2, bounds: bounds)
        XCTAssertNil(history.motion(for: 0, birth: 0))
        history.remember(sample, for: 0)
        try history.begin(.zero, at: 1.5, lifetime: 2, bounds: bounds.insetBy(dx: 5, dy: 5))
        XCTAssertNil(history.motion(for: 0, birth: 0))
    }

    func testTurbulenceTangentMatchesMotionWithoutChangingSpawnRandomness() throws {
        let field = try ParticleTurbulence(["speedmin": 4, "speedmax": 20, "phasemax": 2,
                                            "noisespeed": 1.4, "noisescale": 0.15], bindings: Bindings([:]))
        func sample(_ t: Double, tangent: Bool = false) -> (Vector, Vector, Double) {
            var rng = ParticleRandom(state: 123)
            let motion = field.sample(from: Vector(2, 4, 0, 0), birth: 1.5, age: t, tangent: tangent, random: &rng)
            return (motion.displacement, motion.velocity, rng.next())
        }
        let trail = sample(2, tangent: true)
        XCTAssertEqual(trail.0, sample(2).0)
        XCTAssertEqual(trail.2, sample(2).2)
        let observed = (sample(2.0001).0 - sample(1.9999).0) / 0.0002
        XCTAssertEqual(trail.1.x, observed.x, accuracy: 0.00001)
        XCTAssertEqual(trail.1.y, observed.y, accuracy: 0.00001)
    }

    func testRepulsionAndInvalidPointReferences() throws {
        let bindings = try Bindings([:])
        let spec: Object = ["controlpoint": [["id": 3, "offset": "25 0 0"] as Object]]
        let attraction = try ParticleAttraction(["controlpoint": 3, "scale": -40, "threshold": 50],
                                                system: spec, bindings: bindings)
        XCTAssertEqual(attraction.acceleration(at: .zero, pointer: nil).x, -20)
        XCTAssertThrowsError(try ParticleAttraction(["controlpoint": 7], system: spec, bindings: bindings))
        XCTAssertThrowsError(try ParticleAttraction(["threshold": -1], system: spec, bindings: bindings))
    }

    private func fixture(renderer: Object, speed: Double = 0, rise: Double = 0, drag: Double = 0,
                         spin: Double = 0, count: Int = 1, spray: Bool = false,
                         attraction: Double? = nil) throws -> SpriteSystem {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try context.writePNGRepresentation(of: image, to: directory.appending(path: "stamp.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        var operators: [Object] = [["name": "movement", "drag": drag]]
        if let attraction {
            operators.append(["name": "controlpointattract", "controlpoint": 1, "threshold": 100, "scale": attraction])
        }
        if spray {
            operators += [
                ["name": "alphafade", "fadeintime": 0.2, "fadeouttime": 0.8],
                ["name": "alphachange", "startvalue": 1, "endvalue": 0.5],
                ["name": "sizechange", "startvalue": 0.5, "endvalue": 1.5],
                ["name": "colorchange", "startvalue": "0.5 1 0", "endvalue": "1 0.5 1"],
                ["name": "angularmovement", "drag": 0.3, "force": "0 0 -20"]
            ]
        }
        let emission: Object = spray
            ? ["name": "sphererandom", "instantaneous": count, "rate": 0, "distancemax": 10, "speedmax": 20]
            : ["name": "boxrandom", "instantaneous": count, "rate": 0]
        var initializers: [Object] = [
            ["name": "lifetimerandom", "min": spray ? 1 : 3, "max": 3],
            ["name": "rotationrandom", "min": "0 0 \(spin)"],
            ["name": "velocityrandom", "min": "\(speed) \(rise) 0"]
        ]
        if spray {
            initializers += [
                ["name": "sizerandom", "min": 2, "max": 10],
                ["name": "alpharandom", "min": 0.25, "max": 0.8],
                ["name": "colorrandom", "min": "1 0 0", "max": "0 1 1", "exponent": 2],
                ["name": "angularvelocityrandom", "min": "0 0 -60", "max": "0 0 60"]
            ]
        }
        let setup: Object = [
            "renderer": [renderer], "material": "stamp.png", "operator": operators,
            "controlpoint": [["id": 1, "flags": 1]],
            "emitter": [emission],
            "initializer": initializers
        ]
        let url = directory.appending(path: "layer.json")
        try JSONSerialization.data(withJSONObject: setup).write(to: url)
        return try SpriteSystem("layer.json", layer: [:], resources: SceneResources(SceneArchive(manifestURL: url)),
                                bindings: Bindings([:]))
    }

    private func render(_ system: SpriteSystem, time: Double, pointer: CGPoint? = nil) throws -> [UInt8] {
        let bounds = CGRect(x: 0, y: 0, width: 80, height: 80)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        XCTAssertTrue(try system.draw(system.material.texture.first, time: time,
                                      transform: CGAffineTransform(translationX: 40, y: 40), blend: .normal,
                                      canvas: &canvas, pointer: pointer))
        var pixels = [UInt8](repeating: 0, count: 80 * 80 * 4)
        context.render(canvas, toBitmap: &pixels, rowBytes: 320, bounds: bounds, format: .RGBA8, colorSpace: nil)
        return pixels
    }

    private func red(_ pixels: [UInt8], _ x: Int, _ y: Int) -> UInt8 { pixels[4 * (y * 80 + x)] }
}
