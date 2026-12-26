// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneLightTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 128, height: 96)
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    private func render(_ kind: SurfaceEffect.Kind, _ input: CIImage, _ values: Object,
                        combos: Object = [:], textures: [Any] = [], stock: Bool = false) throws -> CIImage {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let scene = root.appendingPathComponent("scene.json")
        try Data(#"{"objects":[]}"#.utf8).write(to: scene)
        if !textures.isEmpty {
            for (name, color) in [("black.png", CIColor.black), ("white.png", CIColor.white),
                                  ("noise.png", CIColor(red: 0.5, green: 0, blue: 0, alpha: 0.25))] {
                try context.writePNGRepresentation(of: CIImage(color: color).cropped(to: bounds),
                                                   to: root.appendingPathComponent(name),
                                                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            }
        }
        let pass: Object = ["constantshadervalues": values, "combos": combos, "textures": textures]
        let effect = try SurfaceEffect(kind: kind, passes: stock ? [pass, [:], [:], [:], [:]] : [pass], bindings: Bindings([:]),
                                       resources: SceneResources(SceneArchive(manifestURL: scene)))
        return try effect.apply(to: input, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
    }

    private func pixel(_ image: CIImage, _ x: Int = 64, _ y: Int = 48) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return bytes
    }

    func testGodRayGatePreservesColorAndBlendsThroughCoverage() throws {
        let values: Object = ["raythreshold": 0.3, "rayintensity": 0.5, "raylength": 0, "noiseamount": 0]
        let input = CIImage(color: CIColor(red: 0, green: 0.5, blue: 0)).cropped(to: bounds)
        let lit = pixel(try render(.godrays, input, values))
        XCTAssertEqual(lit[0], 0)
        XCTAssertEqual(lit[2], 0)
        // Half intensity adds three quarters of the source color through
        // three quarters coverage, giving 128 * (1 + 0.75 * 0.75).
        XCTAssertEqual(Int(lit[1]), 200, accuracy: 2)
        let blue = CIImage(color: .blue).cropped(to: bounds)
        XCTAssertEqual(pixel(try render(.godrays, blue, values)), pixel(blue))
        XCTAssertEqual(pixel(try render(.godrays, input, values, textures: [NSNull(), "black.png"])), pixel(input))
    }

    func testGodRayNoiseUsesTheSuppliedField() throws {
        let input = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: bounds)
        let values: Object = ["raylength": 0, "rayintensity": 0.5, "noiseamount": 1, "noisesmoothness": 0.2]
        let blocked = try render(.godrays, input, values, textures: [NSNull(), NSNull(), "black.png"])
        let clear = try render(.godrays, input, values, textures: [NSNull(), NSNull(), "white.png"])
        XCTAssertEqual(pixel(blocked), pixel(input))
        XCTAssertEqual(Int(pixel(clear)[0]), 200, accuracy: 2)
    }

    func testStockRayColorIsTintedBeforeClippingAndNoiseGatesCoverage() throws {
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: bounds)
        let darkField: [Any] = [NSNull(), NSNull(), "black.png"]
        for kind in [SurfaceEffect.Kind.shine, .godrays] {
            let flags: Object = ["EDGES": 1]
            // Four times the source times a 1/8 red tint leaves a quarter
            // before the intermediate clamps. Late tinting would give 1/8.
            var settings: Object = ["raythreshold": 0, "raylength": 0, "noiseamount": 0,
                                    "rayintensity": 4.0 / 1.5, "color": "0.125 0 0"]
            let bright = try render(kind, gray, settings, combos: flags, stock: true)
            XCTAssertEqual(Int(pixel(bright)[0]), 192, accuracy: 3)
            XCTAssertEqual(Int(pixel(bright)[1]), 128, accuracy: 2)
            settings["noiseamount"] = 1
            let dark = try render(kind, gray, settings, combos: flags, textures: darkField, stock: true)
            XCTAssertEqual(pixel(dark), pixel(gray))
        }
        let clear = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.5)).cropped(to: bounds)
        let settings: Object = ["raythreshold": 0, "raylength": 0, "rayintensity": 0.5, "noiseamount": 0]
        let rays = try render(.godrays, clear, settings, stock: true)
        XCTAssertEqual(Int(pixel(rays)[3]), 223, accuracy: 2)
        let solid = try render(.godrays, clear, settings, combos: ["NOISE": 0], stock: true)
        XCTAssertEqual(pixel(solid)[3], 255)
        let highlight = CIImage(color: CIColor(red: 0.8, green: 0.8, blue: 0.8)).cropped(to: bounds)
        // 75% coverage between 80% gray and clipped white.
        XCTAssertEqual(Int(pixel(try render(.godrays, highlight, settings, stock: true))[0]), 242, accuracy: 2)
    }

    func testPaintedWavesPreserveUnmaskedArtworkDetail() throws {
        let renderer = try SurfaceRenderer()
        let tile = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        let art = CIImage(color: .black).cropped(to: CGRect(x: 1, y: 1, width: 2, height: 2)).composited(over: tile)
        var values = [SIMD4<Float>](repeating: .zero, count: 12)
        values[0] = SIMD4(Float(SurfaceEffect.Kind.waterwaves.rawValue), 0, 1, 1)
        let mask = CIImage(color: .black).cropped(to: tile.extent)
        let target = CGRect(x: 0, y: 0, width: 1, height: 1)
        let still = try renderer.apply([art, mask, nil, nil], uniforms: values, target: target)
        XCTAssertEqual(pixel(still, 0, 0), [0, 0, 0, 255])
        // A fully painted but zero-amplitude wave must have exactly the
        // same footprint as the adjoining unpainted region.
        let painted = try renderer.apply([art, tile, nil, nil], uniforms: values, target: target)
        XCTAssertEqual(pixel(painted, 0, 0), pixel(still, 0, 0))
    }

    func testStockGodRayIntervalsIncludeTheZeroWeightEndpoint() throws {
        // One bright texel on the 64-wide half-resolution surface. Cast
        // horizontally with a stride of two texels. Adjacent texels see
        // no light, so even a small accumulated step error is visible.
        let stripe = CIImage(color: .white).cropped(to: CGRect(x: 10, y: 0, width: 2, height: 96))
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        for (quality, count) in [30, 50].enumerated() {
            let intervals = count - 1
            let values: Object = ["raythreshold": 0.5, "raylength": Double(intervals) / 16,
                                  "rayintensity": 10, "direction": Double.pi / 2, "blurscale": "0 0"]
            let rays = try render(.godrays, stripe, values,
                                  combos: ["CASTER": 1, "BLENDMODE": 0, "NOISE": 0, "SAMPLES": quality],
                                  stock: true)
            let step = intervals / 2
            let falloff = 1 - Double(step) / Double(intervals)
            // Upsampling puts 3/4 of this texel in each central output pixel.
            let expected = 255 * 0.75 * falloff * 30 / Double(count)
            let x = 10 + 4 * step
            XCTAssertEqual(Double(pixel(rays, x, 48)[3]), expected, accuracy: 2)
            XCTAssertEqual(Double(pixel(rays, x + 1, 48)[3]), expected, accuracy: 2)
        }
    }

    func testGodRayDirectionAndCenterUseAuthorCoordinates() throws {
        let emitter = CIImage(color: .white).cropped(to: CGRect(x: 58, y: 42, width: 12, height: 12))
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        func cast(_ angle: Double?) throws -> CIImage {
            let values: Object = ["raylength": 0.9, "rayintensity": 1, "direction": angle ?? 0,
                                  "center": "0.5 0", "noiseamount": 0, "blurscale": "0 0"]
            return try render(.godrays, emitter, values, combos: ["CASTER": angle == nil ? 0 : 1])
        }
        let up = try cast(0), right = try cast(.pi / 2), fromTop = try cast(nil)
        XCTAssertGreaterThan(pixel(up, 64, 64)[0], 5)
        XCTAssertEqual(pixel(up, 64, 32)[0], 0)
        XCTAssertGreaterThan(pixel(right, 80, 48)[0], 5)
        XCTAssertEqual(pixel(right, 48, 48)[0], 0)
        XCTAssertGreaterThan(pixel(fromTop, 64, 32)[0], 5)
        XCTAssertEqual(pixel(fromTop, 64, 64)[0], 0)
    }

    func testShineOnTranslucentArtworkStaysInsideTheSourceMatte() throws {
        let color = CIColor(red: 1, green: 0, blue: 0, alpha: 0.25)
        let artwork = CIImage(color: color).cropped(to: CGRect(x: 16, y: 16, width: 80, height: 64))
            .composited(over: CIImage(color: .clear).cropped(to: bounds))
        let values: Object = ["color": "1 1 0", "raythreshold": 0, "raylength": 0, "noiseamount": 0]
        let lit = try render(.shine, artwork, values)
        XCTAssertEqual(pixel(lit)[3], pixel(artwork)[3])
        XCTAssertEqual(pixel(lit)[0], pixel(artwork)[0])
        XCTAssertGreaterThan(pixel(lit)[1], 0)
        XCTAssertEqual(pixel(lit, 96, 48), [0, 0, 0, 0])
    }

    func testStockShineCannotDarkenAnEmptyTextMargin() throws {
        let clear = CIImage(color: .clear).cropped(to: bounds)
        let emitter = CIImage(color: .white).cropped(to: CGRect(x: 50, y: 32, width: 28, height: 32))
        let image = emitter.composited(over: clear)
        let bloom = try render(.shine, image, ["raythreshold": 0.6, "raylength": 0.25,
                                               "blurscale": "2 2", "rayintensity": 0.44], stock: true)
        let margin = pixel(bloom, 47, 48)
        XCTAssertGreaterThan(margin[0], 0)
        XCTAssertEqual(Int(margin[0]), Int(margin[3]), accuracy: 1)
        XCTAssertEqual(pixel(bloom, 0, 48), [0, 0, 0, 0])
    }

    func testStockShineAccumulatesColoredSpokesWithAThresholdAndCoverage() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: manifest)
        let resources = try SceneResources(SceneArchive(manifestURL: manifest))
        func sample(_ edges: Int, threshold: Double = 0, green: CGFloat = 0.375) throws -> [UInt8] {
            let gate: Object = ["constantshadervalues": ["raythreshold": threshold, "noiseamount": 0]]
            let cast: Object = ["combos": ["EDGES": edges], "constantshadervalues": ["rayintensity": 0.1]]
            let effect = try SurfaceEffect(kind: .shine, passes: [gate, cast, [:], [:], [:]],
                                           bindings: Bindings([:]), resources: resources)
            let input = CIImage(color: CIColor(red: 0.375, green: green, blue: green)).cropped(to: bounds)
            return try pixel(effect.apply(to: input, time: 0, spectrum: [], pointer: .zero, previousLayers: [:]))
        }
        for (edges, value) in [(2, 105), (3, 115), (4, 131), (5, 150)] {
            let lit = try sample(edges)
            XCTAssertEqual(Int(lit[0]), value, accuracy: 1)
            XCTAssertEqual(lit[3], 255)
        }
        XCTAssertEqual(Int(try sample(4, threshold: 0.4)[0]), 96, accuracy: 1)
        let red = try sample(4, green: 0)
        XCTAssertEqual(Int(red[0]), 131, accuracy: 1)
        XCTAssertEqual(red[1], 0)
        XCTAssertEqual(red[2], 0)
    }

    func testWarpReductionIncludesTheEdgeOfEachSourceFootprint() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try SurfaceRenderer()
        let tile = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        let center = CIImage(color: .black).cropped(to: CGRect(x: 1, y: 1, width: 2, height: 2))
        let input = center.composited(over: tile)
        var controls = [SIMD4<Float>](repeating: .zero, count: 12)
        controls[0].x = Float(SurfaceEffect.Kind.shake.rawValue)
        let target = CGRect(x: 0, y: 0, width: 1, height: 1)
        for count in [1, 2] {
            let uniforms = Array(Array(repeating: controls, count: count).joined())
            let images = [input] + [CIImage?](repeating: nil, count: 3 * count)
            let reduced = try renderer.apply(images, uniforms: uniforms, target: target)
            XCTAssertEqual(Int(pixel(reduced, 0, 0)[0]), 191, accuracy: 1)
            let native = try renderer.apply(images, uniforms: uniforms)
            XCTAssertEqual(pixel(native, 1, 1), [0, 0, 0, 255])
        }
    }

    func testShineBlendsOnlyWhereRaysReachTheSource() throws {
        let dark = CIImage(color: CIColor(red: 0.125, green: 0.25, blue: 0.375)).cropped(to: bounds)
        let emitter = CIImage(color: .white).cropped(to: CGRect(x: 60, y: 44, width: 8, height: 8))
        let source = emitter.composited(over: dark)
        let values: Object = ["raythreshold": 0.5, "raylength": 0.3, "noiseamount": 0,
                              "blurscale": "0 0", "direction": 0, "speed": 0]
        for mode in [0, 22] {
            let output = try render(.shine, source, values, combos: ["BLENDMODE": mode, "EDGES": 4])
            XCTAssertEqual(pixel(output, 10, 10), pixel(source, 10, 10))
            XCTAssertGreaterThan(pixel(output, 54, 48)[0], pixel(source, 54, 48)[0])
            XCTAssertEqual(pixel(output, 54, 48)[3], pixel(source, 54, 48)[3])
        }
    }

    func testParallelShaftsReadIndependentNoiseAndMaskChannels() throws {
        let input = CIImage(color: .black).cropped(to: bounds)
        let values: Object = ["raysmoothness": 1, "colorwexponent": 1, "colorwintensity": 1]
        func sample(_ field: String, mask: String) throws -> Int {
            let result = try render(.shafts, input, values, textures: [NSNull(), field, NSNull(), mask])
            return Int(pixel(result)[0])
        }
        // Two independent half-strength samples give a quarter of the
        // input signal. A smooth transition and midpoint falloff give ~8%.
        XCTAssertEqual(try sample("noise.png", mask: "white.png"), 20, accuracy: 2)
        XCTAssertEqual(try sample("white.png", mask: "white.png"), 129, accuracy: 2)
        XCTAssertEqual(try sample("white.png", mask: "black.png"), 0)
    }

    func testDirectShaftUsesTheTwoNoiseSamplesBeforeWeightingCoverage() throws {
        let input = CIImage(color: .clear).cropped(to: bounds)
        let values: Object = ["raysmoothness": 1, "colorwexponent": 1, "colorwintensity": 1]
        func sample(_ name: String) throws -> Int {
            let result = try render(.shafts, input, values, combos: ["DIRECTDRAW": 1], textures: [NSNull(), name])
            return Int(pixel(result)[0])
        }
        XCTAssertEqual(try sample("white.png"), 64, accuracy: 3)
        XCTAssertEqual(try sample("noise.png"), 2, accuracy: 2)
        XCTAssertEqual(try sample("black.png"), 0)
    }

    func testDirectTrapezoidProjectsInLayerHeights() throws {
        let input = CIImage(color: .clear).cropped(to: bounds)
        let values: Object = ["rayscale": "0 0", "rayfeather": "0.01 0.01", "colorwintensity": 1,
                              "point0": "0.25 0", "point1": "0.75 0", "point2": "1 1", "point3": "0 1"]
        let direct = try render(.shafts, input, values, combos: ["DIRECTDRAW": 1])
        // Halfway down a trapezoid that doubles in width, the projected
        // coordinate is 2/3. Squared remaining coverage gives 1/9.
        XCTAssertEqual(Int(pixel(direct)[0]), 29, accuracy: 3)
        XCTAssertEqual(pixel(direct, 22, 48)[0], 0)
    }

    func testDirectLinearShaftWeightsEmissionByItsCoverage() throws {
        let input = CIImage(color: .clear).cropped(to: bounds)
        let values: Object = ["rayscale": "0 0", "rayfeather": "0.01 0.01", "colorwintensity": 1]
        let direct = try render(.shafts, input, values, combos: ["DIRECTDRAW": 1])
        let alternate = try render(.shafts, input, values, combos: ["DIRECTDRAW": 1, "RENDERING": 1])
        // Halfway down a solid shaft, half intensity and half coverage give 25%.
        XCTAssertEqual(Int(pixel(direct)[0]), 64, accuracy: 3)
        XCTAssertEqual(Int(pixel(alternate)[0]), 15, accuracy: 2)
    }

    func testCornerShaftUsesLayerHeightAndRetainsDirectionalLight() throws {
        let input = CIImage(color: .clear).cropped(to: bounds)
        let values: Object = ["rayscale": "0 0", "rayfeather": "0.01 0.01", "noiseamount": 0]
        let corner = try render(.shafts, input, values,
                                combos: ["DIRECTDRAW": 1, "RAYMODE": 2, "RAYCORNER": 1, "RENDERING": 1])
        // In a 128 x 96 layer the top-right of the centered square is (112, 96).
        // A 24 x 32 offset has a radius of 40 pixels before edge feathering.
        XCTAssertEqual(Int(pixel(corner, 88, 64)[0]), 149, accuracy: 4)
        XCTAssertEqual(pixel(corner, 119, 64)[0], 0)
    }

    func testTexturedCornerUsesSquareFalloffAndSeparateGradientSampler() throws {
        let input = CIImage(color: .clear).cropped(to: bounds)
        let settings: Object = ["rayfeather": "0.01 0.01", "noiseamount": 0, "rayradius": 0,
                                "colorastart": "0 0 0", "colorend": "0 0 0"]
        func corner(_ ramp: String) throws -> CIImage {
            try render(.shafts, input, settings,
                       combos: ["DIRECTDRAW": 1, "RAYMODE": 2, "RAYCORNER": 1, "RENDERING": 1],
                       textures: [NSNull(), "white.png", ramp])
        }
        let white = try corner("white.png")
        // Equal distance from the top and at most that far from the right.
        // The normalized distance is smoothstep(0, 1, 31.5/96), with
        // remaining coverage applied to both the emission and its alpha.
        XCTAssertEqual(Int(pixel(white, 88, 64)[0]), 143, accuracy: 3)
        XCTAssertEqual(Int(pixel(white, 96, 64)[0]), 143, accuracy: 3)
        XCTAssertEqual(pixel(try corner("black.png"), 88, 64)[0], 0)
    }

    func testLinearShaftSmoothnessSoftensTheLightBoundary() throws {
        let input = CIImage(color: .black).cropped(to: bounds)
        func strip(_ softness: Double) throws -> [UInt8] {
            let values: Object = ["rayscale": "0.4 0.1", "raysmoothness": softness,
                                  "rayfeather": "0.01 0.01", "rayspeed": 0]
            let image = try render(.shafts, input, values)
            var bytes = [UInt8](repeating: 0, count: 128 * 4)
            context.render(image, toBitmap: &bytes, rowBytes: 128 * 4,
                           bounds: CGRect(x: 0, y: 48, width: 128, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return (4..<124).map { bytes[$0 * 4] }
        }
        let sharp = try strip(0), smooth = try strip(1)
        func steepestEdge(_ row: [UInt8]) -> Int {
            zip(row, row.dropFirst()).map { abs(Int($0) - Int($1)) }.max() ?? 0
        }
        XCTAssertGreaterThan(steepestEdge(sharp), 80)
        XCTAssertLessThan(steepestEdge(smooth), 15)
        XCTAssertGreaterThan(smooth.max() ?? 0, 30)
    }
}
