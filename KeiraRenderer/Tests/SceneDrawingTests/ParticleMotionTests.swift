// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class ParticleMotionTests: XCTestCase {
    private var folder: URL!
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let size = CGSize(width: 100, height: 80)
    private let single: Object = ["name": "boxrandom", "instantaneous": 1, "rate": 0]

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (name, color, height) in [("red", CIColor.red, 16), ("blue", .blue, 16), ("bar", .red, 8), ("white", .white, 16)] {
            let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 16, height: height))
            try context.writePNGRepresentation(of: image, to: folder.appending(path: name + ".png"), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        }
    }

    override func tearDownWithError() throws {
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    private func scene(
        initializers: [Object] = [], operators: [Object] = [], emitter: Object? = nil,
        material: String = "red.png", maxCount: Int = 1000, overrides: Object = [:],
        wind: Object = [:], scale: String = "1 1 1", flags: Int = 0, exported: Bool = false,
        warmup: Double = 0, animationMode: String? = nil
    ) throws -> SceneComposition {
        var system: Object = [
            "material": material, "emitter": [emitter ?? single], "maxcount": maxCount,
            "initializer": [["name": "lifetimerandom", "min": 4] as Object] + initializers,
            "operator": operators, "flags": flags, "starttime": warmup
        ]
        system["animationmode"] = animationMode
        var project: Object = [
            "general": wind.merging(["orthogonalprojection": ["width": 100, "height": 80]]) { $1 },
            "objects": [["image": "blue.png", "size": "100 80"] as Object,
                        ["particle": "system.json", "origin": "50 40 0", "id": 7,
                         "instanceoverride": overrides, "scale": scale]]
        ]
        if exported { project["camera"] = ["eye": "0 0 0", "center": "0 0 -1", "up": "0 1 0"] }
        let url = folder.appending(path: "scene.json")
        try JSONSerialization.data(withJSONObject: project).write(to: url)
        try JSONSerialization.data(withJSONObject: system).write(to: folder.appending(path: "system.json"))
        return try SceneComposition(archive: SceneArchive(manifestURL: url))
    }

    func testEmitterBrightnessScalesRGBWithoutChangingCoverage() throws {
        let scene = try scene(overrides: ["brightness": 0.5])
        let image = try render(scene, at: 0)
        XCTAssertEqual(red(image, 50, 40), 128, accuracy: 2)
        XCTAssertEqual(image[(40 * 100 + 50) * 4 + 2], 0)
    }

    func testSceneWindDriftsInWorldSpaceAndRespectsLiveEnablement() throws {
        let wind: Object = ["windenabled": ["value": 1, "user": "wind"],
                            "winddirection": "3 4 0", "windstrength": 10]
        let movement: [Object] = [["name": "movement"]]
        let project = try scene(operators: movement, wind: wind, scale: "-2 1 1")
        let drifted = try render(project, at: 2)
        // Acceleration (6, 8) for two seconds puts the center at (62, 56).
        // The rendered bitmap is read from the top scanline down.
        XCTAssertEqual(red(drifted, 62, 24), 255)
        XCTAssertEqual(red(drifted, 50, 40), 0)
        XCTAssertEqual(red(drifted, 38, 24), 0)
        _ = try render(project, at: 3)
        XCTAssertEqual(try render(project, at: 2), drifted)
        try project.update(properties: ["wind": "0"])
        XCTAssertEqual(red(try render(project, at: 2), 50, 40), 255)
        XCTAssertThrowsError(try scene(wind: wind))
        for options: Object in [["winddirection": "0 0 0"], ["winddirection": "0 1 1"], ["windstrength": 10001]] {
            XCTAssertThrowsError(try scene(operators: movement, wind: wind.merging(options) { $1 }))
        }
    }

    func testWorldGravityIgnoresLayerReflectionAndScaleButLaunchVelocityDoesNot() throws {
        for flags in [0, 1, 4, 5] {
            let project = try scene(initializers: [["name": "velocityrandom", "min": "4 0 0"]],
                                    operators: [["name": "movement", "gravity": "8 -3 0"]],
                                    scale: "-2 1 1", flags: flags)
            let frame = try render(project, at: 2)
            // The launch moves 16 units left. Gravity then contributes
            // 16 units right in world space, or 32 left in local space.
            XCTAssertEqual(red(frame, 50, 46), flags & 1 == 1 ? 255 : 0)
            XCTAssertEqual(red(frame, 2, 46), flags & 1 == 1 ? 0 : 255)
        }
    }

    func testExportedRandomOpacityDefaultsEachEndpointIndependently() throws {
        func sample(_ bounds: Object) throws -> Int {
            let initializer = bounds.merging(["name": "alpharandom"]) { $1 }
            let scene = try scene(initializers: [initializer], exported: true)
            return red(try render(scene, at: 0), 50, 40)
        }
        let random = try sample([:])
        XCTAssertGreaterThan(random, 0)
        XCTAssertLessThan(random, 255)
        XCTAssertEqual(random, try sample(["min": 0, "max": 1]))
        XCTAssertEqual(try sample(["min": 0.2]), try sample(["min": 0.2, "max": 1]))
        XCTAssertEqual(try sample(["max": 0.4]), try sample(["min": 0, "max": 0.4]))
        XCTAssertEqual(red(try render(scene(exported: true), at: 0), 50, 40), 255)
    }

    func testRefractedParticleBoostsTheBackdropBeforeSDRClamping() throws {
        let gray = CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4))
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        try context.writePNGRepresentation(of: gray, to: folder.appending(path: "blue.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        func sample(_ gain: Double) throws -> Int {
            let pass: Object = ["shader": "genericparticle", "textures": ["white.png"],
                                "blending": "translucent", "combos": ["REFRACT": 1],
                                "constantshadervalues": ["overbright": gain]]
            try JSONSerialization.data(withJSONObject: ["passes": [pass]])
                .write(to: folder.appending(path: "snow.json"))
            let graph = try scene(initializers: [["name": "alpharandom", "min": 0.5, "max": 0.5]],
                                  material: "snow.json", exported: true)
            return red(try render(graph, at: 0), 50, 40)
        }
        // 40% gray under a half-transparent white sprite. The second
        // boost saturates the source before blending back with gray.
        XCTAssertEqual(try sample(1.5), 128, accuracy: 2)
        XCTAssertEqual(try sample(3), 179, accuracy: 2)
    }

    func testExportedOverlappingAlphaFadeCombinesBothActiveLanes() throws {
        let project = try scene(initializers: [["name": "alpharandom", "min": 0.5, "max": 0.5]],
                                operators: [["name": "alphafade", "fadeintime": 0.5, "fadeouttime": 0]],
                                exported: true)
        // At one eighth of the lifetime the desktop fade is 1.75. Once
        // fade-in ends only the original fade-out curve contributes.
        for (time, value) in [(0.5, 223), (1.0, 96), (1.5, 112), (3.0, 32)] {
            XCTAssertEqual(red(try render(project, at: time), 50, 40), value, accuracy: 1)
        }
    }

    func testOverlappingAlphaFadeUsesAuthoredFadeOutDuration() throws {
        let project = try scene(initializers: [["name": "alpharandom", "min": 0.5]],
                                operators: [["name": "alphafade", "fadeintime": 0.6, "fadeouttime": 0.1]])
        for (time, value) in [(1.0, 53), (2.0, 106), (2.75, 44), (3.0, 35)] {
            XCTAssertEqual(red(try render(project, at: time), 50, 40), value, accuracy: 1)
        }
    }

    private func render(_ scene: SceneComposition, at time: Double) throws -> [UInt8] {
        let frame = try scene.frame(at: time, size: size, pointer: nil)
        var bytes = [UInt8](repeating: 0, count: 100 * 80 * 4)
        context.render(frame, toBitmap: &bytes, rowBytes: 400, bounds: frame.extent, format: .RGBA8, colorSpace: nil)
        return bytes
    }

    private func red(_ pixels: [UInt8], _ x: Int, _ y: Int) -> Int {
        Int(pixels[4 * (y * 100 + x)])
    }

    func testPositionAlphaAndSizeOscillationUseParticleAge() throws {
        let shared: Object = ["frequencymin": 2 * Double.pi, "phasemin": 0, "phasemax": 0]
        func wave(_ name: String, _ low: Double, _ high: Double) -> Object {
            shared.merging(["name": name, "scalemin": low, "scalemax": high, "mask": "1 0 0"]) { $1 }
        }
        let delayed = single.merging(["delay": 0.5]) { $1 }
        let project = try scene(operators: [
            wave("oscillateposition", 12, 12), wave("oscillatealpha", 0.25, 1), wave("oscillatesize", 0.5, 2)
        ], emitter: delayed)
        XCTAssertEqual(red(try render(project, at: 0.25), 50, 40), 0)
        let crest = try render(project, at: 0.75)
        XCTAssertGreaterThan(red(crest, 62, 40), 64)
        XCTAssertEqual(red(crest, 50, 40), 0)
        let trough = try render(project, at: 1.25)
        XCTAssertEqual(red(trough, 38, 40), 64, accuracy: 2)
        XCTAssertEqual(red(trough, 41, 40), 0)
        XCTAssertEqual(try render(project, at: 0.75), crest)
    }

    func testAlphaAndSizeOscillatorsPickStablePeaksAndShiftInSeconds() throws {
        for target in [ParticleOscillator.Target.alpha, .size] {
            var wave: Object = ["scalemin": 0.2, "scalemax": 1, "frequencymin": Double.pi / 2,
                                "phasemin": 1, "phasemax": 1]
            let oscillator = try ParticleOscillator(target, item: wave, bindings: Bindings([:]))
            func sample(_ oscillator: ParticleOscillator, seed: UInt64, age: Double) -> Double {
                var random = ParticleRandom(state: seed)
                var value = ParticleModulation()
                oscillator.apply(to: &value, age: age, moving: false, random: &random)
                return target == .alpha ? value.alpha : value.size
            }

            // A one-second offset at pi/2 radians per second starts at the peak.
            let peaks = (1...1024).map { sample(oscillator, seed: UInt64($0), age: 0) }
            XCTAssertEqual(peaks.reduce(0, +) / Double(peaks.count), 0.6, accuracy: 0.02)
            XCTAssertLessThan(try XCTUnwrap(peaks.min()), 0.22)
            XCTAssertGreaterThan(try XCTUnwrap(peaks.max()), 0.98)
            for (index, peak) in peaks.prefix(32).enumerated() {
                let seed = UInt64(index + 1)
                XCTAssertEqual(sample(oscillator, seed: seed, age: 1), (0.2 + peak) * 0.5, accuracy: 1e-9)
                XCTAssertEqual(sample(oscillator, seed: seed, age: 2), 0.2, accuracy: 1e-9)
                XCTAssertEqual(sample(oscillator, seed: seed, age: 4), peak, accuracy: 1e-9)
            }

            if target == .alpha {
                wave["scalemax"] = nil
                let implicit = try ParticleOscillator(target, item: wave, bindings: Bindings([:]))
                XCTAssertEqual(sample(implicit, seed: 1, age: 0), peaks[0])
            }
            wave["scalemax"] = 0.2
            let constant = try ParticleOscillator(target, item: wave, bindings: Bindings([:]))
            XCTAssertEqual(sample(constant, seed: 1, age: 0), 0.2)
        }
    }

    func testPositionOscillationTravelsAnEllipseAndPreservesDepthPhase() throws {
        func sample(_ item: Object, _ age: Double) throws -> Vector {
            let oscillator = try ParticleOscillator(.position, item: item, bindings: Bindings([:]))
            var random = ParticleRandom(state: 31)
            var value = ParticleModulation()
            oscillator.apply(to: &value, age: age, moving: true, random: &random)
            return value.offset
        }
        let item: Object = ["frequencymin": 1, "frequencymax": 1, "phasemin": 0, "phasemax": 0,
                            "scalemin": 20, "scalemax": 20, "mask": "1 0.5 0.25"]
        XCTAssertEqual(try sample(item, 0), Vector(0, 10, 0, 0))
        let side = try sample(item, .pi / 2)
        XCTAssertEqual(side.x, 20, accuracy: 1e-6)
        XCTAssertEqual(side.y, 0, accuracy: 1e-6)
        XCTAssertEqual(side.z, 5, accuracy: 1e-6)
        XCTAssertEqual(try sample(item, .pi).y, -10, accuracy: 1e-6)
        XCTAssertEqual(try sample(["mask": "0 0 2"], 1), .zero)
    }

    func testGustLaunchSpeedWhenBoundsAreOmitted() throws {
        func speeds(_ bounds: Object) throws -> [Double] {
            let gust = try ParticleGust(bounds.merging(["scale": 0]) { $1 }, bindings: Bindings([:]))
            var random = ParticleRandom(state: 12345)
            return (0..<32).map { gust.sample(birth: Double($0), random: &random).y }
        }
        let implicit = try speeds([:])
        XCTAssertEqual(implicit, try speeds(["speedmin": 100, "speedmax": 250]))
        XCTAssertGreaterThan(Set(implicit).count, 1)
        XCTAssertEqual(try speeds(["speedmin": 4]), try speeds(["speedmin": 4, "speedmax": 4]))
        XCTAssertEqual(try speeds(["speedmax": 4]), try speeds(["speedmin": 1, "speedmax": 4]))
    }

    func testGustRespectsForwardOffsetAndMovementRequirement() throws {
        let gust: Object = ["name": "turbulentvelocityrandom", "scale": 0, "forward": "0 1 0",
                            "normal": "0 0 1", "offset": -Double.pi / 2, "speedmin": 18, "speedmax": 18]
        let staticSprite = try scene(initializers: [gust])
        XCTAssertEqual(red(try render(staticSprite, at: 1), 50, 40), 255)
        let moving = try scene(initializers: [gust], operators: [["name": "movement"]])
        let frame = try render(moving, at: 1)
        XCTAssertEqual(red(frame, 68, 40), 255)
        XCTAssertEqual(red(frame, 50, 40), 0)
    }

    func testScalarGustUsesAuthoredLifetimeBeforeInstanceOverrides() throws {
        let gust: Object = ["name": "turbulentvelocityrandom", "scale": 0, "speedmin": 20, "speedmax": 20]
        let life: Object = ["name": "lifetimerandom", "min": 3, "max": 5]
        let movement: [Object] = [["name": "movement"]]
        // 20 * 1.8 / 4 = 9 units per second, regardless of the sampled
        // lifetime. Layer speed still multiplies this velocity.
        let plume = try scene(initializers: [life, gust], operators: movement, overrides: ["lifetime": 2, "speed": 2])
        let frame = try render(plume, at: 1)
        XCTAssertEqual(red(frame, 50, 22), 255)
        XCTAssertEqual(red(frame, 50, 31), 0)
        let brief = try scene(initializers: [["name": "lifetimerandom", "min": 0.25], gust], operators: movement)
        XCTAssertEqual(red(try render(brief, at: 0.125), 50, 31), 255)

        // A chosen heading or a second velocity initializer requests a
        // direct impulse rather than the scalar travel convention.
        let directed = try scene(initializers: [gust.merging(["forward": "0 1 0"]) { $1 }], operators: movement)
        XCTAssertEqual(red(try render(directed, at: 1), 50, 20), 255)
        let mixed = try scene(initializers: [gust, ["name": "velocityrandom", "min": "10 0 0"]], operators: movement)
        XCTAssertEqual(red(try render(mixed, at: 1), 60, 20), 255)
    }

    func testExportedGustSpeedIsIndependentOfLifetime() throws {
        let gust: Object = ["name": "turbulentvelocityrandom", "scale": 0, "speedmin": 20, "speedmax": 20]
        for duration in [3, 5] {
            let life: Object = ["name": "lifetimerandom", "min": duration, "max": duration]
            let plume = try scene(initializers: [life, gust], operators: [["name": "movement"]], exported: true)
            let frame = try render(plume, at: 1)
            XCTAssertEqual(red(frame, 50, 20), 255)
            XCTAssertEqual(red(frame, 50, 31), 0)
        }
    }

    func testExportedPickerShiftsColorChangeBeforeTinting() throws {
        let change: Object = ["name": "colorchange", "startvalue": "1 0.75 0", "endvalue": "1 0 0", "endtime": 0.6]
        let graph = try scene(operators: [change], material: "white.png",
                              overrides: ["colorn": "0.8 0.6 0.1"], exported: true)
        // The initial color moves to the picker and the final hue moves
        // by the same amount, retaining the picker's saturation and value.
        for (time, green) in [(0.0, 92), (1.2, 54), (2.5, 15)] {
            let frame = try render(graph, at: time)
            let offset = (40 * 100 + 50) * 4
            XCTAssertEqual(Int(frame[offset]), 163, accuracy: 2)
            XCTAssertEqual(Int(frame[offset + 1]), green, accuracy: 2)
            XCTAssertEqual(Int(frame[offset + 2]), 3, accuracy: 2)
        }
    }

    func testZeroRadiusConeKeepsHeadingAndSign() throws {
        let beam: Object = ["name": "sphererandom", "rate": 0, "instantaneous": 1, "cone": 1, "speedmin": 15]
        let positive = try scene(operators: [["name": "movement"]], emitter: beam)
        XCTAssertEqual(red(try render(positive, at: 1), 65, 40), 255)
        let flipped = beam.merging(["sign": "-1 0 0"]) { $1 }
        let negative = try scene(operators: [["name": "movement"]], emitter: flipped)
        XCTAssertEqual(red(try render(negative, at: 1), 35, 40), 255)
        XCTAssertThrowsError(try scene(emitter: beam.merging(["cone": 1.1]) { $1 }))
    }

    func testChangingTurbulenceAndBiasedSpeedAreSeekable() throws {
        let project = try scene(
            initializers: [
                ["name": "velocityrandom", "speedmin": "-4 0 0", "speedmax": "6 0 0", "exponent": 3],
                ["name": "turbulentvelocityrandom", "speedmin": 3, "noisespeed": 2, "phasemax": 1]
            ],
            operators: [
                ["name": "movement", "drag": 0.2],
                ["name": "turbulence", "noisespeed": 0.7, "noisescale": 0.1,
                 "mask": "0 1 0", "speedmin": 5, "speedmax": 16],
                ["name": "oscillatealpha", "frequencymin": 1, "frequencymax": 3]
            ], emitter: ["name": "boxrandom", "rate": 2]
        )
        let reference = try render(project, at: 3.125)
        XCTAssertNotEqual(try render(project, at: 3.625), reference)
        _ = try render(project, at: 900_000_000)
        XCTAssertEqual(try render(project, at: 3.125), reference)
    }

    func testRandomColorUsesOneInterpolationWeightForAllChannels() throws {
        func pixel(from start: String, to end: String) throws -> [Int] {
            let project = try scene(
                initializers: [["name": "colorrandom", "min": start, "max": end, "exponent": 2]],
                material: "white.png"
            )
            let bytes = try render(project, at: 0)
            let index = (40 * 100 + 50) * 4
            return bytes[index..<(index + 3)].map(Int.init)
        }
        let grey = try pixel(from: "0 0 0", to: "255 255 255")
        XCTAssertEqual(grey[0], grey[1])
        XCTAssertEqual(grey[1], grey[2])
        XCTAssertGreaterThan(grey[0], 0)
        XCTAssertLessThan(grey[0], 255)
        let gradient = try pixel(from: "0 255 0", to: "255 0 255")
        XCTAssertEqual(gradient[0], grey[0])
        XCTAssertEqual(gradient[2], grey[0])
        XCTAssertEqual(gradient[0] + gradient[1], 255, accuracy: 1)
    }

    func testContinuousOpacitySamplesBirthTimeAcrossWarmupRateAndSeek() throws {
        let keys: [Object] = [["frame": 0, "value": 1], ["frame": 1, "value": 0]]
        let alpha: Object = ["value": 0.2, "animation": ["keyframes": keys, "fps": 1, "mode": "mirror"]]
        let project = try scene(initializers: [["name": "velocityrandom", "min": "20 0 0"]],
                                operators: [["name": "movement"]],
                                emitter: ["name": "boxrandom", "rate": 1, "distancemax": "0 0 0"],
                                overrides: ["rate": 2, "alpha": alpha], warmup: 0.5)
        let frame = try render(project, at: 1)
        // At double playback speed, births are half a scene second apart.
        XCTAssertEqual(red(frame, 90, 40), 255, accuracy: 1)
        XCTAssertEqual(red(frame, 70, 40), 128, accuracy: 1)
        XCTAssertEqual(red(frame, 50, 40), 0)
        _ = try render(project, at: 2)
        XCTAssertEqual(try render(project, at: 1), frame)

        let prewarmed = try scene(initializers: [["name": "velocityrandom", "min": "20 0 0"]],
                                   operators: [["name": "movement"]],
                                   emitter: ["name": "boxrandom", "rate": 1, "distancemax": "0 0 0"],
                                   overrides: ["alpha": alpha], warmup: 2)
        XCTAssertEqual(red(try render(prewarmed, at: 0), 70, 40), 255, accuracy: 1)
    }

    func testDesktopPreRollRunsBeforePlaybackRate() throws {
        let graph = try scene(initializers: [["name": "velocityrandom", "min": "10 0 0"]],
                              operators: [["name": "movement"]],
                              emitter: ["name": "sphererandom", "rate": 0.5, "distancemax": 0],
                              overrides: ["rate": 0.25], exported: true, warmup: 3)
        // The first birth is already one second old. The next two scene
        // seconds advance the particle by only half a simulation second.
        XCTAssertEqual(red(try render(graph, at: 0), 60, 40), 255)
        XCTAssertEqual(red(try render(graph, at: 2), 65, 40), 255)
    }

    func testExportedGustPreRollAndIndependentChildSharePlaybackClock() throws {
        let gust: Object = ["name": "turbulentvelocityrandom", "scale": 0, "speedmin": 10, "speedmax": 10]
        let spec: Object = [
            "material": "white.png", "starttime": 3,
            "emitter": [["name": "boxrandom", "rate": 2]],
            "initializer": [["name": "lifetimerandom", "min": 10] as Object, gust],
            "operator": [["name": "movement"]]
        ]
        let url = folder.appending(path: "parent.json")
        var parent = spec
        parent["children"] = [["name": "child.json", "origin": "30 0 0"]]
        try JSONSerialization.data(withJSONObject: spec).write(to: folder.appending(path: "child.json"))
        try JSONSerialization.data(withJSONObject: parent).write(to: url)
        let system = try SpriteSystem("parent.json", layer: ["instanceoverride": ["rate": 0.4]],
                                      resources: SceneResources(SceneArchive(manifestURL: url)),
                                      bindings: Bindings([:]), exported: true)
        for (time, count, top) in [(0.0, 6, 25.0), (2.5, 8, 35.0)] {
            var canvas = CIImage(color: .black).cropped(to: CGRect(x: -10, y: -10, width: 100, height: 100))
            var centers: [CGPoint] = []
            _ = try system.draw(system.material.texture.first, time: time, transform: .identity, blend: .normal,
                                canvas: &canvas, sink: { source, placement, _, _, _ in
                let rect = source.extent.applying(placement)
                centers.append(CGPoint(x: rect.midX, y: rect.midY))
            })
            for x in [0.0, 30.0] {
                let heights = centers.filter { abs($0.x - x) < 1e-5 }.map(\.y)
                XCTAssertEqual(heights.count, count)
                XCTAssertEqual(try XCTUnwrap(heights.max()), top, accuracy: 1e-5)
            }
        }
    }

    func testExportedInstanceSpeedScalesGravityAndLaunchVelocity() throws {
        let velocity: Object = ["name": "velocityrandom", "min": "10 0 0"]
        let movement: Object = ["name": "movement", "gravity": "20 0 0"]
        let graph = try scene(initializers: [velocity], operators: [movement], overrides: ["speed": 0.25], exported: true)
        // At t=2, v*t + a*t²/2 is 60. The layer scales all of it to 15.
        let pixels = try render(graph, at: 2)
        XCTAssertEqual(red(pixels, 65, 40), 255)
        XCTAssertEqual(red(pixels, 95, 40), 0)
    }

    func testExportedSlowTrailHasNoImplicitMinimumLength() throws {
        let renderer: Object = ["length": 0.007, "maxlength": 3]
        let bindings = try Bindings([:])
        let trail = try SpriteTrail(renderer, bindings: bindings, exported: true)
        for (speed, expected) in [(0.0, 0.0), (30, 0.21), (100, 0.7), (200, 1.4), (700, 3.0)] {
            XCTAssertEqual(trail.stretch(at: speed), expected, accuracy: 1e-6)
        }
        let limited = renderer.merging(["minlength": 0.5]) { $1 }
        XCTAssertEqual(try SpriteTrail(limited, bindings: bindings, exported: true).stretch(at: 30), 0.5)
        XCTAssertEqual(try SpriteTrail(renderer, bindings: bindings).stretch(at: 30), 1)
    }

    func testExportedSizeChangeScalesBothDiameterAndOperatorRange() throws {
        let ramp: Object = ["name": "sizechange", "starttime": 0.5]
        func width(_ size: Double, _ operators: [Object], time: Double = 0) throws -> Int {
            let graph = try scene(initializers: [["name": "sizerandom", "min": 16]], operators: operators,
                                  overrides: ["size": size], exported: true)
            let pixels = try render(graph, at: time)
            return (0..<100).filter { red(pixels, $0, 40) > 127 }.count
        }
        XCTAssertEqual(try width(0.5, []), 8)
        XCTAssertEqual(try width(0.5, [ramp]), 4)
        XCTAssertEqual(try width(2, []), 32)
        XCTAssertEqual(try width(2, [ramp]), 64)
        // Three seconds into a four-second life the ramp is halfway
        // from full size to its default end value of zero.
        XCTAssertEqual(try width(2, [ramp], time: 3), 32)
        XCTAssertEqual(try width(2, [ramp.merging(["endvalue": 1]) { $1 }], time: 3), 64)
    }

    func testExportedAlphaAndColorChangesDefaultToZeroAtEnd() throws {
        for name in ["alphachange", "colorchange"] {
            let graph = try scene(operators: [["name": name, "starttime": 0.5]], overrides: ["alpha": 0.5],
                                  exported: true)
            XCTAssertEqual(red(try render(graph, at: 1), 50, 40), 128, accuracy: 2)
            XCTAssertEqual(red(try render(graph, at: 3), 50, 40), 64, accuracy: 2)
        }
    }

    func testDesktopPickerReplacesColoredRangeEvenWithoutAlphaOverride() throws {
        let range: Object = ["name": "colorrandom", "min": "159 96 32", "max": "160 96 32"]
        let graph = try scene(initializers: [range], material: "white.png",
                              overrides: ["colorn": "0.75 0.75 0.75"], exported: true)
        let frame = try render(graph, at: 0)
        for channel in 0..<3 {
            XCTAssertEqual(Int(frame[(40 * 100 + 50) * 4 + channel]), 143, accuracy: 2)
        }
    }

    private func launchSamples(directions: String?, minimum: Double, picker: String) throws -> [(CGPoint, Vector)] {
        var emitter: Object = ["name": "sphererandom", "distancemin": minimum,
                               "distancemax": 320, "instantaneous": 4096, "rate": 0]
        emitter["directions"] = directions
        let color: Object = ["name": "colorrandom", "min": "110 92 20", "max": "170 110 40"]
        let spec: Object = ["material": "white.png", "maxcount": 4096, "emitter": [emitter], "initializer": [color]]
        let url = folder.appending(path: "samples.json")
        try JSONSerialization.data(withJSONObject: spec).write(to: url)
        let system = try SpriteSystem("samples.json", layer: ["instanceoverride": ["colorn": picker]],
                                      resources: SceneResources(SceneArchive(manifestURL: url)),
                                      bindings: Bindings([:]), exported: true)
        var result = [(CGPoint, Vector)]()
        var canvas = CIImage(color: .black).cropped(to: CGRect(x: -350, y: -350, width: 700, height: 700))
        _ = try system.draw(system.material.texture.first, time: 0, transform: .identity, blend: .normal,
                            canvas: &canvas, sink: { source, placement, tint, _, _ in
            let rect = source.extent.applying(placement)
            result.append((CGPoint(x: rect.midX, y: rect.midY), tint))
        })
        XCTAssertEqual(result.count, 4096)
        return result
    }

    func testExportedSphereProjectsVolumeBeforeApplyingMinimumAndAxisScale() throws {
        // The mean absolute coordinate of a uniform unit ball is 3/8.
        // The mean length after projection onto a plane is 3π/16.
        for minimum in [0.0, 160.0] {
            let line = try launchSamples(directions: "1 0 0", minimum: minimum, picker: "1 1 1")
            let disk = try launchSamples(directions: "1 0.03 0", minimum: minimum, picker: "1 1 1")
            let x = line.map { abs($0.0.x) }
            let radii = disk.map { hypot($0.0.x, $0.0.y / 0.03) }
            XCTAssertTrue((x + radii).allSatisfy { (minimum...320).contains($0) })
            XCTAssertEqual(x.reduce(0, +) / 4096, minimum + (320 - minimum) * 3 / 8, accuracy: 5)
            XCTAssertEqual(radii.reduce(0, +) / 4096, minimum + (320 - minimum) * 3 * .pi / 16, accuracy: 5)
            XCTAssertEqual(line.map { $0.1 }, disk.map { $0.1 })
        }
    }

    func testExportedSphereDefaultsToDiskAndProjectsExplicitDepthOnFlatCamera() throws {
        let disk = try launchSamples(directions: nil, minimum: 320, picker: "1 1 1")
        let radii = disk.map { hypot($0.0.x, $0.0.y) }
        XCTAssertTrue(radii.allSatisfy { abs($0 - 320) < 1e-5 })
        for minimum in [160.0, 320.0] {
            let sphere = try launchSamples(directions: "1 1 1", minimum: minimum, picker: "1 1 1")
            let projected = sphere.map { hypot($0.0.x, $0.0.y) }
            // A uniform 3D radius sample has mean 3/4 before remapping.
            // The mean XY projection of a unit direction is π/4.
            let mean = (minimum + (320 - minimum) * 0.75) * .pi / 4
            XCTAssertEqual(projected.reduce(0, +) / 4096, mean, accuracy: 5)
            XCTAssertEqual(disk.map { $0.1 }, sphere.map { $0.1 })
        }
    }

    func testExportedPerspectivePreservesCoverageUntilClipping() throws {
        for z in [0, 20, 30, 40] {
            let emitter = single.merging(["origin": "0 0 \(z)"]) { $1 }
            let graph = try scene(emitter: emitter, overrides: ["alpha": 0.5], flags: 4, exported: true)
            // An 80-unit projection at 95 degrees has a 36.65-unit focal length.
            XCTAssertEqual(red(try render(graph, at: 0), 50, 40), z == 40 ? 0 : 128, accuracy: 2)
        }
    }

    func testExportedPickerShiftsRandomEndpointsInHSVFromTheirRGBMidpoint() throws {
        let samples = try launchSamples(directions: "1 1 0", minimum: 10, picker: "0.68235 0.35294 0.16078")
        let low = try XCTUnwrap(samples.min { $0.1.x < $1.1.x }).1
        let high = try XCTUnwrap(samples.max { $0.1.x < $1.1.x }).1
        // The endpoints retain their relative hue and saturation. The
        // green channel changes by just one code value across the range.
        for channel in 0..<3 {
            XCTAssertEqual(low[channel] * 255, [98.3, 31.5, 4.7][channel], accuracy: 0.3)
            XCTAssertEqual(high[channel] * 255, [139.2, 32.5, 8.4][channel], accuracy: 0.3)
        }
    }

    func testAnimatedOpacityPickerReplacesRandomSpawnTint() throws {
        let range: Object = ["name": "colorrandom", "min": "95 95 95", "max": "96 96 96"]
        let keys: [Object] = [["frame": 0, "value": 0.5], ["frame": 1, "value": 0]]
        let track: Object = ["value": 0.2, "animation": ["c0": keys,
                            "options": ["fps": 1, "length": 1, "mode": "single"]]]
        let animated = try scene(initializers: [range], material: "white.png",
                                 overrides: ["colorn": "1 1 1", "alpha": track])
        XCTAssertEqual(red(try render(animated, at: 0), 50, 40), 128, accuracy: 1)
        XCTAssertEqual(red(try render(animated, at: 1), 50, 40), 0)
        let plain = try scene(initializers: [range], material: "white.png", overrides: ["colorn": "1 1 1"])
        XCTAssertEqual(red(try render(plain, at: 0), 50, 40), 95, accuracy: 1)
    }

    func testExplicitOpacityTintsSpawnAndSpriteWhileKeepingTheRandomRange() throws {
        let range: Object = ["name": "colorrandom", "min": "159 128 64", "max": "160 128 64"]
        func sample(_ overrides: Object) throws -> Int {
            let graph = try scene(initializers: [range], material: "white.png", overrides: overrides)
            return Int(red(try render(graph, at: 0), 50, 40))
        }
        let picker = "0.5 1 1"
        XCTAssertEqual(try sample(["colorn": picker]), 80, accuracy: 1)
        XCTAssertEqual(try sample(["colorn": picker, "alpha": 1]), 40, accuracy: 1)
        XCTAssertEqual(try sample(["colorn": picker, "alpha": 0.5]), 20, accuracy: 1)
        XCTAssertEqual(try sample(["alpha": 0.5]), 80, accuracy: 1)
    }

    func testExportedTiltProjectsSpinningSpritesOntoTheCanvas() throws {
        let angle = Double.pi / 3
        let pitch = "\(angle) 0 0", yaw = "0 \(angle) 0"
        func spans(_ rotation: Any, spin: String = "0 0 0") throws -> [Int] {
            let graph = try scene(
                initializers: [["name": "sizerandom", "min": 24], ["name": "rotationrandom", "min": rotation],
                               ["name": "angularvelocityrandom", "min": spin]],
                operators: [["name": "angularmovement"]], exported: true
            )
            let pixels = try render(graph, at: 1)
            return [(0..<100).filter { red(pixels, $0, 40) > 127 }.count,
                    (0..<80).filter { red(pixels, 50, $0) > 127 }.count]
        }
        XCTAssertEqual(try spans(pitch), [24, 12])
        XCTAssertEqual(try spans(yaw), [12, 24])
        XCTAssertEqual(try spans(0, spin: pitch), [24, 12])
        XCTAssertEqual(try spans(Double.pi / 2), [24, 24])
    }

    func testLegacyExportWithoutEmitterIDUsesClockwiseRadiansForScalarAndVectorAngles() throws {
        let emitter: Object = ["name": "sphererandom", "rate": 0, "instantaneous": 1,
                               "directions": "1 1 0", "distancemin": 0, "distancemax": 0]
        for angle: Any in [-Double.pi / 4, "0 0 -0.785398163"] {
            let project = try scene(
                initializers: [["name": "sizerandom", "min": 24], ["name": "rotationrandom", "min": angle]],
                emitter: emitter, material: "bar.png", exported: true
            )
            let pixels = try render(project, at: 0)
            XCTAssertEqual(red(pixels, 57, 33), 255)
            XCTAssertEqual(red(pixels, 57, 47), 0)
            XCTAssertEqual(red(pixels, 60, 40), 0)
        }
    }

    func testSheetPlaybackKeepsTheDefaultRandomTurnAndRespectsExplicitZero() throws {
        func sprite(_ mode: String?, bounds: Object) throws -> [UInt8] {
            let rotation: Object = ["name": "rotationrandom"]
            let system = try scene(
                initializers: [["name": "sizerandom", "min": 24], rotation.merging(bounds) { $1 }],
                material: "bar.png", exported: true, animationMode: mode
            )
            return try render(system, at: 0)
        }
        let turn = try sprite(nil, bounds: ["max": "0 0 \(2 * Double.pi)"])
        let still = try sprite(nil, bounds: ["max": 0])
        XCTAssertNotEqual(turn, still)
        for mode in ["sequence", "randomframe"] {
            XCTAssertEqual(try sprite(mode, bounds: [:]), turn)
            XCTAssertEqual(try sprite(mode, bounds: ["max": 0]), still)
        }
    }

    func testEditorRotationAndSpinAreClockwiseRadians() throws {
        let emitter = single.merging(["id": 6, "distancemax": "0 0 0"]) { $1 }
        let angle = "0 0 \(Double.pi / 4)"
        let project = try scene(
            initializers: [["name": "sizerandom", "min": 24], ["name": "rotationrandom", "min": angle],
                           ["name": "angularvelocityrandom", "min": angle]],
            operators: [["name": "angularmovement"]], emitter: emitter, material: "bar.png"
        )
        let atBirth = try render(project, at: 0)
        // Raster rows start at the top, so the right tip points down.
        XCTAssertEqual(red(atBirth, 57, 47), 255)
        XCTAssertEqual(red(atBirth, 57, 33), 0)
        let quarterTurn = try render(project, at: 1)
        XCTAssertEqual(red(quarterTurn, 50, 49), 255)
        XCTAssertEqual(red(quarterTurn, 59, 40), 0)
    }

    func testAngularAccelerationAndNegativeDrag() throws {
        let project = try scene(
            initializers: [["name": "sizerandom", "min": 16], ["name": "velocityrandom", "speedmin": "10 0 0"]],
            operators: [["name": "angularmovement", "force": "0 0 180"], ["name": "movement", "drag": -1]],
            material: "bar.png"
        )
        let start = try render(project, at: 0)
        XCTAssertEqual(red(start, 56, 40), 255)
        XCTAssertEqual(red(start, 50, 46), 0)
        let turned = try render(project, at: 1)
        // A 90-degree turn and x displacement 10 * (e - 1).
        XCTAssertEqual(red(turned, 67, 46), 255)
        XCTAssertEqual(red(turned, 73, 40), 0)
    }

    func testRejectsInvalidRangesAndUnboundedGain() throws {
        let invalid: [Object] = [
            ["name": "oscillateposition", "frequencymin": -1],
            ["name": "oscillatealpha", "scalemax": 1.01],
            ["name": "oscillatesize", "phasemin": 3, "phasemax": 2],
            ["name": "turbulence", "speedmin": "nan"],
            ["name": "movement", "drag": -10], ["name": "angularmovement", "drag": -20]
        ]
        for item in invalid { XCTAssertThrowsError(try scene(operators: [item]), "\(item)") }
        XCTAssertThrowsError(try scene(initializers: [["name": "alpharandom", "exponent": -1]]))
        XCTAssertThrowsError(try scene(initializers: [["name": "turbulentvelocityrandom", "normal": "1 0 0"]]))
        XCTAssertThrowsError(try scene(operators: Array(repeating: ["name": "oscillatealpha"], count: 25)))
    }

    func testFullPoolKeepsFirstBirthUntilItExpires() throws {
        let project = try scene(
            initializers: [["name": "velocityrandom", "min": "8 0 0"]],
            operators: [["name": "movement"]],
            emitter: ["name": "boxrandom", "rate": 10000, "instantaneous": 1], maxCount: 1
        )
        let initial = try render(project, at: 3)
        XCTAssertEqual(red(initial, 74, 40), 255)
        XCTAssertEqual(red(initial, 50, 40), 0)
        XCTAssertEqual(red(try render(project, at: 4), 50, 40), 255)
        XCTAssertEqual(try render(project, at: 900_000_003), initial)
    }

    func testClockAndCountHaveSeparateEmissionSemantics() throws {
        let clock: Object = ["user": "clock", "value": 0]
        let burst = try scene(overrides: ["count": 0, "rate": clock])
        XCTAssertEqual(red(try render(burst, at: 0.1), 50, 40), 0)
        try burst.update(properties: ["clock": "0.001"])
        XCTAssertEqual(red(try render(burst, at: 0.1), 50, 40), 255)

        let periodic = try scene(emitter: ["name": "boxrandom", "rate": 2],
                                 overrides: ["rate": clock, "count": 0.5])
        try periodic.update(properties: ["clock": "0.5"])
        XCTAssertEqual(red(try render(periodic, at: 1.99), 50, 40), 0)
        XCTAssertEqual(red(try render(periodic, at: 2), 50, 40), 255)
        try periodic.update(properties: ["clock": "0"])
        XCTAssertEqual(red(try render(periodic, at: 500), 50, 40), 0)

        let omitted = try scene(emitter: ["name": "boxrandom"])
        XCTAssertEqual(red(try render(omitted, at: 0.099), 50, 40), 0)
        XCTAssertEqual(red(try render(omitted, at: 0.1), 50, 40), 255)
        let silent = try scene(emitter: ["name": "boxrandom", "rate": 0])
        XCTAssertEqual(red(try render(silent, at: 1), 50, 40), 0)
    }

    func testReservedRateUsesDesktopPercentAndPreservesOrdinaryClockLinks() throws {
        let movement: [Object] = [["name": "movement"]]
        let velocity: [Object] = [["name": "velocityrandom", "min": "10 0 0"]]
        let builtin = try scene(initializers: velocity, operators: movement,
                                overrides: ["rate": ["user": "rate", "value": 0]])
        try builtin.update(properties: ["rate": "0"])
        XCTAssertEqual(red(try render(builtin, at: 0.02), 70, 40), 255)
        let standard = try scene(initializers: velocity, operators: movement, overrides: ["rate": 0.5])
        XCTAssertEqual(red(try render(standard, at: 4), 70, 40), 255)
    }

    func testFullPoolPausesContinuousEmissionUntilRelease() throws {
        let initializer: [Object] = [["name": "lifetimerandom", "min": 0.14, "max": 0.14]]
        let emitter: Object = ["name": "boxrandom", "rate": 4]
        let limited = try scene(initializers: initializer, emitter: emitter, maxCount: 1)
        // The first sprite lives from .25 to .39. A fresh interval
        // starts at .39, so the next sprite arrives at .64.
        for (time, value) in [(0.25, 255), (0.51, 0), (0.65, 255), (0.52, 0), (1.04, 255)] {
            XCTAssertEqual(red(try render(limited, at: time), 50, 40), value)
        }
        let spare = try scene(initializers: initializer, emitter: emitter, maxCount: 2)
        XCTAssertEqual(red(try render(spare, at: 0.51), 50, 40), 255)
    }

    func testBirthWindowMatchesSequentialFixedLifetimePool() {
        for period in [1, 2, 7, 13] {
            for burst in [0, 1, 3, 8] {
                for capacity in [1, 3, 6] {
                    var accepted = Array(0..<min(burst, capacity))
                    for tick in 1...32 {
                        func alive(_ id: Int) -> Bool { tick - max(0, id - burst + 1) < period }
                        accepted.removeAll { !alive($0) }
                        if accepted.count < capacity { accepted.append(tick + burst - 1) }
                        let window = ParticleBirths(attempts: tick, burst: burst, capacity: capacity, period: period)
                        XCTAssertLessThanOrEqual(window.active.count, capacity)
                        XCTAssertEqual(window.active.map { window[$0] }.filter(alive), accepted)
                    }
                }
            }
        }
    }
}
