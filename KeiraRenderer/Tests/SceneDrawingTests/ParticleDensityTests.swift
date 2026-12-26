// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class ParticleDensityTests: XCTestCase {
    private let output = CGRect(x: 0, y: 0, width: 128, height: 64)

    private func system(_ emitter: Object, count: Any = 1, size: Any = 1, maxCount: Int = 100_000,
                        lifetime: Object = ["name": "lifetimerandom", "min": 4],
                        operators: [Object] = [], layer: Object? = nil, warmup: Double = 0,
                        bindings: Bindings? = nil, stream: ParticleStream? = nil) throws -> SpriteSystem {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        try CIContext().writePNGRepresentation(of: image, to: folder.appending(path: "point.png"), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let spec: Object = [
            "material": "point.png", "maxcount": maxCount, "emitter": [emitter], "initializer": [lifetime],
            "operator": operators, "starttime": warmup
        ]
        let url = folder.appending(path: "test.json")
        try JSONSerialization.data(withJSONObject: spec).write(to: url)
        let archive = try SceneArchive(manifestURL: url)
        return try SpriteSystem("test.json", layer: layer ?? ["instanceoverride": ["count": count, "size": size]],
                                resources: SceneResources(archive), bindings: bindings ?? Bindings([:]), stream: stream)
    }

    private func samples(_ system: SpriteSystem, _ t: Double, budget: ParticleFrameBudget = ParticleFrameBudget(),
                         scale: Double = 1) throws -> [CGPoint] {
        var points = [CGPoint]()
        var canvas = CIImage(color: .black).cropped(to: output)
        let placement = CGAffineTransform(translationX: 64, y: 32).scaledBy(x: scale, y: scale)
        _ = try system.draw(system.material.texture.first, time: t, transform: placement,
                            blend: .normal, canvas: &canvas, budget: budget, sink: { image, matrix, _, _, _ in
            let box = image.extent.applying(matrix)
            points.append(CGPoint(x: box.midX, y: box.midY))
        })
        return points
    }

    func testPageBoundaryAndFullyCulledTailKeepEarlierSprites() throws {
        let pass = try SpritePass()
        let view = CGRect(x: 0, y: 0, width: 4, height: 2)
        let canvas = CIImage(color: .black).cropped(to: view)
        let sprite = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 2))
        let batch = pass.batch(view, over: canvas, normalMap: nil, refraction: nil, budget: ParticleFrameBudget())
        for _ in 0..<4096 {
            try batch.append(sprite, .identity, Vector(1, 0, 0, 1), 1, .normal)
        }
        try batch.append(sprite, .init(translationX: 50, y: 0), .white, 1, .normal)
        XCTAssertEqual(batch.instances.count, 4096)
        try batch.append(sprite, .init(translationX: 2, y: 0), Vector(0, 0, 1, 1), 1, .normal)
        try batch.append(sprite, .init(translationX: 50, y: 0), .white, 1, .normal)
        XCTAssertEqual(batch.instances.count, 1)
        let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
        var pixels = [UInt8](repeating: 0, count: 32)
        CIContext().render(image, toBitmap: &pixels, rowBytes: 16, bounds: view, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertEqual(Array(pixels[0..<4]), [255, 0, 0, 255])
        XCTAssertEqual(Array(pixels[8..<12]), [0, 0, 255, 255])
    }

    func testFrameLimitsSpanSystemsAndChargeOnlyOccupiedSlots() throws {
        let dense = try system(["name": "boxrandom", "rate": 100_000])
        let budget = ParticleFrameBudget()
        XCTAssertTrue(try samples(dense, 0, budget: budget).isEmpty)
        XCTAssertEqual(try samples(dense, 0.001, budget: budget).count, 100)
        try budget.simulate(65_436, work: 1)
        XCTAssertThrowsError(try samples(dense, 0.001, budget: budget))
        XCTAssertThrowsError(try samples(dense, 1))
        XCTAssertThrowsError(try ParticleFrameBudget().simulate(1025, work: 2048))
        try budget.draw(area: 134_217_728, startsRun: true)
        XCTAssertThrowsError(try budget.draw(area: 1, startsRun: true))
        let burst = try system(["name": "boxrandom", "instantaneous": 8500, "rate": 0])
        XCTAssertEqual(try samples(burst, 1).count, 8500)
        XCTAssertTrue(try samples(burst, 4).isEmpty)
        let expired = try system(["name": "boxrandom", "instantaneous": 90_000, "rate": 1])
        XCTAssertEqual(try samples(expired, 5).count, 4)
    }

    func testBoxUsesHalfExtentsAndExplicitMinimumPreservesAsymmetry() throws {
        var emitter: Object = ["name": "boxrandom", "instantaneous": 100, "rate": 0, "distancemax": "48 24 0"]
        let all = try samples(system(emitter), 0)
        XCTAssertEqual(all.count, 100)
        for x in [false, true] {
            for y in [false, true] {
                XCTAssertTrue(all.contains { ($0.x > 64) == x && ($0.y > 32) == y })
            }
        }
        emitter["distancemin"] = "10 0 0"
        let asymmetric = try samples(system(emitter), 0)
        XCTAssertTrue(asymmetric.allSatisfy { $0.x >= 74 && $0.y >= 32 })
        emitter["sign"] = "-1 1 0"
        let signed = try samples(system(emitter), 0)
        XCTAssertTrue(signed.allSatisfy { $0.x <= 54 && $0.y >= 32 })
    }

    func testExportedBoxDefaultsBeforeDirectionScalingAndHonorsExplicitZero() throws {
        let bare: Object = ["name": "boxrandom", "instantaneous": 200, "rate": 0]
        let center = CGPoint(x: 64, y: 32)
        XCTAssertEqual(try samples(system(bare), 0), Array(repeating: center, count: 200))
        for metadata: Object in [["id": 3], ["directions": "1 5 0"]] {
            var emitter = bare.merging(metadata) { _, value in value }
            let implicit = try samples(system(emitter), 0, scale: 1.0 / 48)
            XCTAssertEqual(implicit.count, 200)
            let limit = (metadata["directions"] == nil ? 256.0 : 1280.0) / 48
            XCTAssertTrue(implicit.contains { $0.y > center.y + 0.9 * limit })
            XCTAssertTrue(implicit.contains { $0.y < center.y - 0.9 * limit })
            emitter["distancemax"] = "256 256 0"
            XCTAssertEqual(try samples(system(emitter), 0, scale: 1.0 / 48), implicit)
            emitter["distancemax"] = "0 0 0"
            XCTAssertEqual(try samples(system(emitter), 0), Array(repeating: center, count: 200))
        }
    }

    func testOversubscribedVariableLifetimeKeepsOccupantUntilRenewal() throws {
        let project = try system(["name": "boxrandom", "rate": 40, "origin": "2 0 0"], count: 1_000_000,
                                 maxCount: 1, lifetime: ["name": "lifetimerandom", "min": 4, "max": 8],
                                 operators: [["name": "movement", "gravity": "2 0 0"]])
        let first = try XCTUnwrap(samples(project, 2).first)
        XCTAssertEqual(first.x, 70, accuracy: 1e-5)
        XCTAssertEqual(try samples(project, 18).count, 1)
        XCTAssertEqual(try samples(project, 2), [first])
        XCTAssertThrowsError(try samples(project, 1e12))
    }

    func testRepeatedPresetKeepsCanonicalPhaseAndIsolatesSiblingBirths() throws {
        let first: Object = ["id": 40, "particle": "Particles/Point.json", "visible": false]
        let second: Object = ["id": 41, "particlesystem": "particles\\point.json"]
        let other: Object = ["id": 42, "particle": "other.json"]
        let plan = ParticleStream.layers([second, first, other], ids: [41: 0, 40: 1, 42: 2], selectable: false)
        let canonical = try XCTUnwrap(plan[1])
        let duplicate = try XCTUnwrap(plan[0])
        XCTAssertEqual(canonical.seed(emitter: 0), 41)
        XCTAssertEqual(canonical.seed(emitter: 1), 41 &+ 0x2545F4914F6CDD1D)
        XCTAssertEqual(plan[2]?.seed(emitter: 0), 43)
        XCTAssertNotEqual(duplicate.childScope, canonical.childScope)
        let emitter: Object = ["name": "boxrandom", "rate": 5, "distancemax": "20 20 0"]
        let points = try samples(system(emitter, layer: first, stream: canonical), 3)
        let neighbours = try samples(system(emitter, layer: second, stream: duplicate), 3)
        XCTAssertEqual(points.count, 15)
        XCTAssertEqual(neighbours.count, 15)
        XCTAssertFalse(points.contains { neighbours.contains($0) })
    }

    func testSelectedAndAnonymousParticleStreamsAreStableAndIndependent() throws {
        let first: Object = ["id": 40, "particle": "point.json"]
        let second: Object = ["id": 41, "particle": "point.json"]
        let both = ParticleStream.layers([first, second], ids: [40: 0, 41: 1], selectable: true)
        let only = ParticleStream.layers([second], ids: [41: 0], selectable: true)
        XCTAssertEqual(try XCTUnwrap(both[1]).seed(emitter: 0), try XCTUnwrap(only[0]).seed(emitter: 0))
        let anonymous: Object = ["particle": "point.json"]
        let plan = ParticleStream.layers([anonymous, anonymous], ids: [:], selectable: false)
        XCTAssertNotEqual(plan[0]?.seed(emitter: 0), plan[1]?.seed(emitter: 0))
    }

    func testAdjacentLayersDoNotReplayEachOthersBirths() throws {
        let emitter: Object = ["name": "boxrandom", "rate": 5, "distancemax": "20 20 0"]
        let left = try system(emitter, layer: ["id": 40])
        let right = try system(emitter, layer: ["id": 41])
        let points = try samples(left, 3)
        let neighbours = try samples(right, 3)
        XCTAssertEqual(points.count, 15)
        XCTAssertEqual(neighbours.count, 15)
        XCTAssertFalse(points.contains { neighbours.contains($0) })
        XCTAssertEqual(try samples(left, 3), points)
    }

    func testVariableLifetimesKeepOldSurvivorsWhenShorterOnesExpire() throws {
        func setup(_ cap: Int) throws -> SpriteSystem {
            try system(["name": "boxrandom", "rate": 4], maxCount: cap,
                       lifetime: ["name": "lifetimerandom", "min": 2, "max": 5],
                       operators: [["name": "movement", "gravity": "1 0 0"]])
        }
        let bounded = try setup(16)
        let all = try setup(20)
        var survivor = false
        for tick in 20...52 {
            let time = Double(tick) / 4
            let possible = try samples(all, time)
            let points = try samples(bounded, time)
            XCTAssertEqual(points, Array(possible.prefix(16)))
            // At acceleration 1 a particle older than 16 ticks travels >8.
            if possible.count <= 16 && points.contains(where: { $0.x > 72 }) { survivor = true }
        }
        XCTAssertTrue(survivor)
        let budget = ParticleFrameBudget()
        try budget.simulate(65_536 - 19, work: 1)
        XCTAssertThrowsError(try samples(bounded, 6, budget: budget))
    }

    func testAnimatedCountIntegratesPausesAndMirroredCyclesAcrossSeeks() throws {
        let keys: [Object] = [["frame": 0, "value": 0], ["frame": 1, "value": 0, "back": ["x": -0.5, "y": -0.1]],
                              ["frame": 2, "value": 2]]
        let options: Object = ["fps": 1, "length": 2, "mode": "mirror"]
        let count: Object = ["value": 1, "animation": ["options": options, "c0": keys]]
        let project = try system(["name": "boxrandom", "rate": 4], count: count)
        XCTAssertEqual(try samples(project, 1).count, 0)
        XCTAssertEqual(try samples(project, 2).count, 4)
        XCTAssertEqual(try samples(project, 4).count, 8)
        XCTAssertEqual(try samples(project, 8).count, 8)
        XCTAssertEqual(try samples(project, 2).count, 4)
        let invalid: Object = ["value": 1, "animation": ["options": options, "c0": [["frame": 0, "value": -1]]]]
        XCTAssertThrowsError(try system(["name": "boxrandom"], count: invalid))
    }

    func testSlowContinuousEmitterCanStartPopulatedAndKeepItsPlaybackRate() throws {
        func setup(speed: Double, warmup: Double = 10, delay: Double = 0) throws -> SpriteSystem {
            try system(["name": "boxrandom", "rate": 0.2, "delay": delay],
                       lifetime: ["name": "lifetimerandom", "min": 8],
                       operators: [["name": "movement", "gravity": "2 0 0"]],
                       layer: ["instanceoverride": ["rate": speed]], warmup: warmup)
        }
        let project = try setup(speed: 0.25)
        // Two births at simulation seconds 5 and 10. One scene second
        // later they should have advanced by a quarter second each.
        let start = try samples(project, 0)
        XCTAssertEqual(start.map(\.x), [89, 64])
        XCTAssertEqual(try samples(project, 1).map(\.x), [91.5625, 64.0625])
        XCTAssertEqual(try samples(project, 0), start)
        XCTAssertTrue(try samples(setup(speed: 0), 0).isEmpty)
        XCTAssertTrue(try samples(setup(speed: 0.25, warmup: 6), 0).isEmpty)
        XCTAssertTrue(try samples(setup(speed: 0.25, delay: 1), 0).isEmpty)
    }

    func testAudioRateIntegratesPlaybackAndPrerollOncePerFrame() throws {
        let source = """
            const bins = engine.registerAudioBuffers(16);
            export function update() { return 0.5 + bins.average[0]; }
            """
        let layer: Object = ["particle": "test.json", "instanceoverride": ["rate": ["script": source, "value": 1]]]
        let data = try JSONSerialization.data(withJSONObject: ["objects": [layer]])
        for enabled in [true, false] {
            var skipped = 0
            let scene = try document(data, limit: 8192, sceneScriptEnabled: enabled,
                                     onDisabledScript: { skipped += 1 })
            let record = try XCTUnwrap((scene["objects"] as? [Object])?.first)
            let bindings = try Bindings([:], sceneScriptEnabled: enabled)
            let project = try system(["name": "boxrandom", "rate": 2],
                                     lifetime: ["name": "lifetimerandom", "min": 20],
                                     layer: record, warmup: 2, bindings: bindings)
            try bindings.validateScripts(in: scene)
            XCTAssertEqual(skipped, enabled ? 0 : 1)
            XCTAssertEqual(bindings.usesSpectrum, enabled)
            func count(_ t: Double, _ level: Float = 0) throws -> Int {
                try bindings.beginFrame(time: t, canvas: output.size, size: output.size, pointer: nil,
                                        spectrum: level == 0 ? [] : Array(repeating: level, count: 128))
                return try samples(project, t).count
            }
            XCTAssertEqual(try count(0), enabled ? 2 : 4)
            XCTAssertEqual(try count(1), enabled ? 3 : 6)
            XCTAssertEqual(try count(2, 1), enabled ? 6 : 8)
            XCTAssertEqual(try count(2), enabled ? 6 : 8)
            XCTAssertEqual(try count(3), enabled ? 7 : 10)
            XCTAssertEqual(try count(1), enabled ? 3 : 6)
        }
    }

    func testScriptedCountIntegratesOnPlaybackClockAndKeepsEarlierBirths() throws {
        let count = """
            const bins = engine.registerAudioBuffers(16);
            export function update() { return bins.average[0] * 2; }
            """
        let rate = "export function update() { return 0.5; }"
        let overrides: Object = ["count": ["script": count, "value": 0], "rate": ["script": rate, "value": 1]]
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let project = try system(["name": "boxrandom", "rate": 2], maxCount: 16,
                                 lifetime: ["name": "lifetimerandom", "min": 1.5],
                                 layer: ["instanceoverride": overrides], bindings: bindings)
        XCTAssertTrue(bindings.usesSpectrum)
        func births(_ time: Double, _ level: Float) throws -> Int {
            try bindings.beginFrame(time: time, canvas: output.size, size: output.size, pointer: nil,
                                    spectrum: Array(repeating: level, count: 128))
            return try samples(project, time).count
        }
        XCTAssertEqual(try births(0, 1), 0)
        XCTAssertEqual(try births(1, 1), 2)
        XCTAssertEqual(try births(2, 0), 2)
        XCTAssertEqual(try births(2, 1), 2)
        XCTAssertEqual(try births(3, 0.5), 3)
        XCTAssertEqual(try births(4, 0), 1)
        XCTAssertEqual(try births(1, 1), 2)
    }

    func testLiveCountCompactionPreservesBirthTotalAndRecentTimes() throws {
        let history = ParticleCountHistory(Track(.white))
        for frame in 0...2048 {
            let time = Double(frame) / 16
            XCTAssertEqual(try history.advance(to: time, sceneTime: time), time)
        }
        XCTAssertEqual(history.time(at: 127.625), 127.625)
        XCTAssertEqual(try history.advance(to: 2, sceneTime: 1), 2)
        XCTAssertEqual(history.time(at: 1), 1)
    }

    func testAnimatedSizeGatesVisibilityAndRetainsLiveRangeCheck() throws {
        let emitter: Object = ["name": "boxrandom", "rate": 0, "instantaneous": 1]
        let keys: [Object] = [
            ["frame": 0, "value": 0], ["frame": 45, "value": 0], ["frame": 46, "value": 1],
            ["frame": 60, "value": 1001]
        ]
        let options: Object = ["fps": 30, "length": 60, "mode": "mirror"]
        let size: Object = ["value": 1, "animation": ["options": options, "c0": keys]]
        let project = try system(emitter, size: size)
        XCTAssertTrue(try samples(project, 1.5).isEmpty)
        XCTAssertEqual(try samples(project, 46.0 / 30).count, 1)
        XCTAssertThrowsError(try samples(project, 2))
        XCTAssertTrue(try samples(project, 1.5).isEmpty)
        XCTAssertThrowsError(try system(emitter, size: -1))
    }

    func testNoiseRemapMovesSpritesDeterministicallyAndRejectsUnknownInputs() throws {
        let emitter: Object = ["name": "boxrandom", "rate": 0, "instantaneous": 3]
        let velocity: Object = ["name": "remapvalue", "output": "velocity", "transformfunction": "simplexnoise",
                                "outputrangemin": "8 -3 0", "outputrangemax": "16 3 0", "transforminputscale": 10]
        let speed: Object = ["name": "remapvalue", "output": "speed", "flags": 3, "transformfunction": "fbmnoise",
                             "outputrangemin": -1, "outputrangemax": 1, "transforminputscale": 8]
        let project = try system(emitter, operators: [velocity, speed, ["name": "movement"]])
        let first = try samples(project, 1)
        XCTAssertEqual(first.count, 3)
        XCTAssertNotEqual(first.first, first.last)
        XCTAssertTrue(first.allSatisfy { (71...81).contains($0.x) })
        XCTAssertNotEqual(try samples(project, 2), first)
        XCTAssertEqual(try samples(project, 1), first)
        var invalid = velocity
        invalid["transformfunction"] = "unknown"
        XCTAssertThrowsError(try system(emitter, operators: [invalid, ["name": "movement"]]))
    }
}
