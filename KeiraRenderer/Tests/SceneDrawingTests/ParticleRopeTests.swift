// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class ParticleRopeTests: XCTestCase {
    func testSparseControlPointSlotsKeepIDsAndChargeHoles() throws {
        let point: Object = ["id": 3, "offset": "1 2 3"]
        let system: Object = ["controlpoint": [NSNull(), point, NSNull()] as [Any]]
        let points = try system.particleControlPoints()
        let bindings = try Bindings([:])
        XCTAssertEqual(try ParticleAnchor(id: 3, points: points, bindings: bindings).offset.x, 1)
        XCTAssertThrowsError(try ParticleAnchor(id: 1, points: points, bindings: bindings))
        let invalid: Object = ["controlpoint": [false]]
        XCTAssertThrowsError(try invalid.particleControlPoints())
        let over: Object = ["controlpoint": Array(repeating: NSNull(), count: 33)]
        XCTAssertThrowsError(try over.particleControlPoints())
    }

    private func fixture(_ renderer: Object, extraRenderer: Object? = nil, instance: Object = [:],
                         emitter: Object, initializer: Object,
                         points: [Object] = [["id": 0], ["id": 1, "offset": "40 0 0"]],
                         operators: [Object] = [["name": "movement"]]) throws -> SpriteSystem {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try CIContext().writePNGRepresentation(of: image, to: folder.appending(path: "beam.png"), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let spec: Object = [
            "renderer": [renderer, extraRenderer].compactMap { $0 }, "material": "beam.png", "emitter": [emitter],
            "initializer": [initializer, ["name": "lifetimerandom", "min": 4]],
            "controlpoint": points,
            "operator": operators
        ]
        let path = folder.appending(path: "rope.json")
        try JSONSerialization.data(withJSONObject: spec).write(to: path)
        let archive = try SceneArchive(manifestURL: path)
        return try SpriteSystem("rope.json", layer: ["instanceoverride": instance],
                                resources: SceneResources(archive), bindings: Bindings([:]))
    }

    private func segments(_ system: SpriteSystem, time: Double, spectrum: [Float] = [],
                          pointer: CGPoint? = nil) throws -> [CGRect] {
        var output = [CGRect]()
        var canvas = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 128))
        _ = try system.draw(system.material.texture.first, time: time, transform: .init(translationX: 40, y: 40),
                            blend: .normal, canvas: &canvas, pointer: pointer, spectrum: spectrum,
                            sink: { image, transform, _, _, _ in
            output.append(image.extent.applying(transform))
        })
        XCTAssertLessThanOrEqual(output.count, system.capacity)
        return output
    }

    func testInstanceControlPointSpaceAndPointerLock() throws {
        func emit(_ flags: Int, enabled: Bool = true) throws -> CGRect {
            let system = try fixture(["name": "sprite"], instance: ["controlpoint1": "24 19 0", "enabled": enabled],
                                     emitter: ["name": "boxrandom", "instantaneous": 1, "rate": 0,
                                               "controlpoint": 1, "distancemax": "0 0 0"],
                                     initializer: ["name": "sizerandom", "min": 4],
                                     points: [["id": 1, "offset": "3 0 0", "flags": flags]])
            return try XCTUnwrap(segments(system, time: 0, pointer: CGPoint(x: 9, y: 13)).first)
        }
        XCTAssertEqual(try emit(0).midX, 64, accuracy: 0.001)
        XCTAssertEqual(try emit(0, enabled: false).midX, 43, accuracy: 0.001)
        XCTAssertEqual(try emit(2).midX, 24, accuracy: 0.001)
        XCTAssertEqual(try emit(1).midX, 12, accuracy: 0.001)
    }

    func testPointOverrideKeepsOperatorOffsetAndRecomputesSpace() throws {
        let bindings = try Bindings([:])
        let spec: Object = ["controlpoint": [["id": 1, "offset": "2 0 0", "flags": 2] as Object]]
        let points = try ParticleControlPoints(spec, overrides: ["controlpoint1": [120, 20, 0]], bindings: bindings)
        let camera = CGAffineTransform(scaleX: 2, y: 2)
        let matrix = camera.translatedBy(x: 100, y: 20).scaledBy(x: -2, y: 1)
        let local = points.positions(at: 0, transform: matrix, camera: camera)
        XCTAssertEqual(local[1]?.x, -10)
        let force = try ParticleAttraction(["controlpoint": 1, "origin": "20 0 0", "scale": 1, "threshold": 20],
                                           system: spec, bindings: bindings)
        XCTAssertEqual(force.acceleration(at: .zero, pointer: nil, points: local).x, 0.5, accuracy: 0.001)
        XCTAssertEqual(force.acceleration(at: .zero, pointer: nil), .zero)
        XCTAssertTrue(points.positions(at: 0, transform: .init(scaleX: 0, y: 0), camera: camera).isEmpty)
    }

    func testCursorRopeUsesBirthPositionAndForgetsStaleMotion() throws {
        let rope = try fixture(["name": "rope", "flags": 1],
                               emitter: ["name": "sphererandom", "rate": 4, "flags": 2],
                               initializer: ["name": "sizerandom", "min": 4],
                               points: [["id": 0, "flags": 1, "offset": "3 2 0"]])
        let start = CGPoint(x: 20, y: 40), finish = CGPoint(x: 60, y: 40)
        XCTAssertTrue(try segments(rope, time: 0, pointer: start).isEmpty)
        let path = try segments(rope, time: 1, pointer: finish)
        XCTAssertEqual(path.map { $0.midX.rounded() }, [38, 48, 58])
        XCTAssertEqual(path.map { $0.midY.rounded() }, [42, 42, 42])
        XCTAssertEqual(try segments(rope, time: 1, pointer: finish), path)
        XCTAssertTrue(try segments(rope, time: 0, pointer: start).isEmpty)
        XCTAssertEqual(try segments(rope, time: 1, pointer: finish), path)
        XCTAssertTrue(try segments(rope, time: 2).isEmpty)
        XCTAssertTrue(try segments(rope, time: 3, pointer: start).isEmpty)
        XCTAssertTrue(try segments(rope, time: 8, pointer: finish).isEmpty)
    }

    func testRopeFlagsRequireMatchingCursorBinding() throws {
        let emitter: Object = ["name": "sphererandom", "flags": 2]
        let size: Object = ["name": "sizerandom", "min": 5]
        let cursor: [Object] = [["id": 0, "flags": 1]]
        let rope: Object = ["name": "rope", "flags": 1]
        XCTAssertThrowsError(try fixture(rope, emitter: emitter, initializer: size))
        XCTAssertThrowsError(try fixture(rope, emitter: ["name": "sphererandom"], initializer: size, points: cursor))
        for renderer: Object in [["name": "rope", "flags": 2], ["name": "ropetrail", "flags": 1]] {
            XCTAssertThrowsError(try fixture(renderer, emitter: emitter, initializer: size, points: cursor))
        }
    }

    func testRopeJoinsMirroredBirthSequenceAndSubdivides() throws {
        let line: Object = ["name": "mapsequencebetweencontrolpoints", "count": 3, "limitbehavior": "mirror"]
        let burst: Object = ["name": "sphererandom", "rate": 0, "instantaneous": 4]
        let rope = try fixture(["name": "rope"], emitter: burst, initializer: line)
        let result = try segments(rope, time: 0.5)
        XCTAssertEqual(result.map(\.midX), [50, 70, 70])
        let curved = try fixture(["name": "rope", "subdivision": 3], emitter: burst, initializer: line)
        XCTAssertEqual(try segments(curved, time: 0.5).count, 9)
    }

    func testInstanceTracksEvaluateOncePerFrameAcrossSeeks() throws {
        func track(_ start: String, _ end: String) -> Object {
            let keys: [Object] = [["frame": 0, "value": start], ["frame": 10, "value": end]]
            return ["value": start, "animation": ["fps": 10, "frames": 10, "mode": "mirror", "keyframes": keys]]
        }
        let instance: Object = ["alpha": track("0.25", "0.75"), "colorn": track("1 0 0", "0 1 0")]
        let system = try fixture(["name": "sprite"], instance: instance,
                                 emitter: ["name": "boxrandom", "rate": 0, "instantaneous": 1],
                                 initializer: ["name": "colorrandom", "min": "255 0 0"])
        var canvas = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        var samples = [Vector]()
        for time in [0.0, 0.5, 1.0, 1.5, 0.5] {
            _ = try system.draw(system.material.texture.first, time: time, transform: .identity, blend: .normal,
                                canvas: &canvas, sink: { _, _, tint, alpha, _ in
                samples.append(Vector(tint.x, tint.y, tint.z, alpha))
            })
        }
        let halfway = Vector(0.25, 0.25, 0, 0.5)
        XCTAssertEqual(samples, [Vector(1, 0, 0, 0.25), halfway, Vector(0, 1, 0, 0.75), halfway, halfway])
    }

    func testTrailFollowsMeasuredMotionOverAuthoredTimeWindow() throws {
        let system = try fixture(["name": "ropetrail", "length": 0.5, "segments": 4],
                                 emitter: ["name": "boxrandom", "rate": 0, "instantaneous": 1],
                                 initializer: ["name": "velocityrandom", "min": "40 0 0"])
        let result = try segments(system, time: 1)
        XCTAssertEqual(result.map(\.midX), [62.5, 67.5, 72.5, 77.5])
        XCTAssertEqual(try segments(system, time: 0.25).last?.maxX, 50)
        XCTAssertEqual(try segments(system, time: 1), result)
    }

    func testTrailUsesOneTextureAcrossTheEntireTravelWindow() throws {
        let trail = try ParticleRope(["length": 0.4, "segments": 4], isTrail: true,
                                     capacity: 1, bindings: Bindings([:]))
        let pass = try SpritePass()
        let bounds = CGRect(x: 0, y: 0, width: 80, height: 16)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        // Only the head quarter emits light. Tiling the whole texture
        // onto each segment would produce four isolated bright dashes.
        let texture = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 48, width: 8, height: 16))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 64)))
        let batch = pass.batch(bounds, over: canvas, normalMap: nil, refraction: nil, budget: ParticleFrameBudget())
        let points = (0...4).map { Vector(Double(1 + 4 * $0), 2, 0, 0) }
        XCTAssertTrue(try trail.drawTrail(points, firstFraction: 1, width: 4, tint: .white, alpha: 1,
                                          image: texture, transform: .init(scaleX: 4, y: 4),
                                          camera: .identity, blend: .normal, canvas: &canvas, batch: batch, sink: nil))
        XCTAssertEqual(batch.instances.count, 4)
        XCTAssertEqual(batch.runs.count, 1)
        let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
        var pixels = [UInt8](repeating: 0, count: 80 * 16 * 4)
        CIContext().render(image, toBitmap: &pixels, rowBytes: 320, bounds: bounds, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertEqual([16, 32, 48, 64].map { pixels[(8 * 80 + $0) * 4] }, [0, 0, 0, 255])
        XCTAssertEqual((0..<16).filter { pixels[($0 * 80 + 64) * 4] > 0 }.count, 4)
    }

    func testGrowingAndTurningRibbonSharesEdgesAndPartialUVs() throws {
        let trail = try ParticleRope(["length": 1, "segments": 4], isTrail: true,
                                     capacity: 1, bindings: Bindings([:]))
        let bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
        let batch = SpriteBatch(bounds)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        let path = [Vector(4, 10, 0, 0), Vector(12, 10, 0, 0), Vector(12, 26, 0, 0)]
        let image = CIImage(color: .white).cropped(to: CGRect(x: 6, y: 3, width: 8, height: 8))
        XCTAssertTrue(try trail.drawTrail(path, firstFraction: 0.5, width: 4, tint: .white, alpha: 1,
                                          image: image, transform: .identity, camera: .identity, blend: .normal,
                                          canvas: &canvas, batch: batch, sink: nil))
        let a = try XCTUnwrap(batch.instances.first), b = try XCTUnwrap(batch.instances.last)
        XCTAssertEqual(a.tile.y, 0.625)
        XCTAssertEqual(a.tile.w, b.tile.y)
        XCTAssertEqual(b.tile.w, 1)
        XCTAssertEqual(a.placement.x + a.axes.z, b.placement.x)
        XCTAssertEqual(a.placement.y + a.axes.w, b.placement.y)
        XCTAssertEqual(a.axes.x + a.placement.z, b.axes.x)
        XCTAssertEqual(a.axes.y + a.placement.w, b.axes.y)
    }

    func testOneAxisSpherePreservesItsRadiusAndUsesBothSidesOfTheLine() throws {
        for (axis, cone) in [("1 0 0", 0), ("0 1 0", 1)] {
            let system = try fixture(["name": "sprite"],
                                     emitter: ["name": "sphererandom", "rate": 0, "instantaneous": 64,
                                               "directions": axis, "distancemin": 10, "distancemax": 30, "cone": cone],
                                     initializer: ["name": "sizerandom", "min": 2])
            let frames = try segments(system, time: 0.5)
            XCTAssertEqual(frames.count, 64)
            let offsets = frames.map { (axis == "1 0 0" ? $0.midX : $0.midY) - 40 }
            XCTAssertTrue(offsets.allSatisfy { (10...30).contains(abs($0)) })
            XCTAssertTrue(offsets.contains { $0 < -20 })
            XCTAssertTrue(offsets.contains { $0 > 20 })
            XCTAssertTrue(frames.allSatisfy { (axis == "1 0 0" ? $0.midY : $0.midX) == 40 })
        }
    }

    func testVortexAndLegacySignsPreserveRadius() throws {
        let system = try fixture(["name": "sprite"],
                                 emitter: ["name": "sphererandom", "rate": 0, "instantaneous": 1,
                                           "distancemin": 20, "cone": 1, "sign": "12 -5 0"],
                                 initializer: ["name": "sizerandom", "min": 8],
                                 operators: [["name": "movement"], ["name": "vortex", "distanceinner": 25,
                                                                     "speedinner": 10 * Double.pi]])
        let frame = try XCTUnwrap(segments(system, time: 1).first)
        XCTAssertEqual(frame.midX, 40, accuracy: 0.001)
        XCTAssertEqual(frame.midY, 60, accuracy: 0.001)
    }

    func testVortexUsesOnlyTheSelectedHostSpectrumBands() throws {
        let vortex: Object = ["name": "vortex", "distanceinner": 25, "speedinner": 10 * Double.pi,
                              "audioprocessingmode": 3, "audioprocessingfrequencyend": 0]
        let system = try fixture(["name": "sprite"],
                                 emitter: ["name": "sphererandom", "rate": 0, "instantaneous": 1,
                                           "distancemin": 20, "cone": 1],
                                 initializer: ["name": "rotationrandom", "exponent": 0],
                                 operators: [["name": "movement"], vortex])
        XCTAssertTrue(system.usesSpectrum)
        let silent = try segments(system, time: 1)
        XCTAssertEqual(silent.first?.midX, 60)
        var bands = [Float](repeating: 1, count: 128)
        XCTAssertEqual(try segments(system, time: 1, spectrum: bands).first?.midY, 60)
        for bin in 0..<4 { bands[bin] = 0; bands[64 + bin] = 0 }
        XCTAssertEqual(try segments(system, time: 1, spectrum: bands), silent)
        XCTAssertThrowsError(try ParticleAudio(["audioprocessingmode": 3, "audioprocessingfrequencyend": 64],
                                               bindings: Bindings([:])))
    }

    func testSpriteAndTrailShareBirthsButBothConsumeCapacity() throws {
        let system = try fixture(["name": "sprite"], extraRenderer: ["name": "spritetrail", "maxlength": 3],
                                 emitter: ["name": "boxrandom", "rate": 0, "instantaneous": 1],
                                 initializer: ["name": "velocityrandom", "min": "20 0 0"])
        let result = try segments(system, time: 1)
        XCTAssertEqual(system.capacity, 2)
        XCTAssertEqual(result.map(\.midX), [60, 60])
        XCTAssertEqual(result.map(\.width), [8, 24])
    }

    func testCircularSequenceAndBounds() throws {
        let system = try fixture(["name": "sprite"],
                                 emitter: ["name": "sphererandom", "rate": 0, "instantaneous": 4,
                                           "distancemin": 20],
                                 initializer: ["name": "mapsequencearoundcontrolpoint", "count": 4])
        let frames = try segments(system, time: 1)
        XCTAssertEqual(frames.map { $0.midX.rounded() }, [60, 40, 20, 40])
        XCTAssertEqual(frames.map { $0.midY.rounded() }, [40, 60, 40, 20])
        let bindings = try Bindings([:])
        let renderer = try ParticleRope(["segments": 16, "subdivision": 16],
                                        isTrail: true, capacity: 1300, bindings: bindings)
        XCTAssertLessThanOrEqual(renderer.steps * 1300, 4096)
        for invalid: Object in [["segments": 1000], ["subdivision": -1], ["length": -2]] {
            XCTAssertThrowsError(try ParticleRope(invalid, isTrail: true, capacity: 1, bindings: bindings))
        }
        XCTAssertThrowsError(try ParticleVortex(["distanceinner": 100, "distanceouter": 2],
                                               system: [:], bindings: bindings))
    }
}
