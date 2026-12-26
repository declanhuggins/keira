// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class WorkshopEffectTests: XCTestCase {
    private let prefix = "workshop/example/effects/"
    private let path = "effects/workshop/example/custom/effect.json"

    private func fixture(_ objects: [String: Object], images: [String: CIImage] = [:],
                         document: Object = [:]) throws -> SceneResources {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let scene = root.appendingPathComponent("scene.json")
        var files = objects
        files["scene.json"] = document
        for (key, object) in files {
            let file = root.appendingPathComponent(key)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object).write(to: file)
        }
        if !images.isEmpty {
            let context = CIContext(options: [.cacheIntermediates: false])
            for (name, image) in images {
                let file = root.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try context.writePNGRepresentation(of: image, to: file,
                                                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            }
        }
        return try SceneResources(SceneArchive(manifestURL: scene))
    }

    private func single(_ name: String, shader: String? = nil) throws -> SceneResources {
        let material = "materials/" + prefix + name + ".json"
        let effect: Object = ["passes": [["material": material]], "dependencies": [material, "absent.frag"]]
        return try fixture([path: effect, material: ["passes": [["shader": prefix + (shader ?? name)]]]])
    }

    func testKnownMetadataResolvesWithoutShaderSourceAndPreservesBindings() throws {
        let resources = try single("tint")
        let binding = ["user": "tone", "value": "1 1 1"]
        let pass: Object = ["constantshadervalues": ["color": binding], "textures": [NSNull(), "mask"]]
        let effect: Object = ["file": path, "visible": true, "passes": [pass]]
        let desc = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: effect, resources: resources))
        XCTAssertEqual(desc["file"] as? String, "effects/tint/effect.json")
        let output = try XCTUnwrap(try desc.objects("passes", limit: 1).first)
        XCTAssertEqual((output["constantshadervalues"] as? Object)?["color"] as? [String: String], binding)
        XCTAssertEqual((output["textures"] as? [Any])?.last as? String, "mask")
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: effect, resources: single("tint", shader: "scroll")))
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: effect, resources: single("unrelated")))
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: effect, resources: single("shake")))
        XCTAssertNil(try WorkshopEffect.resolve(path: "effects/custom/effect.json", effect: effect, resources: resources))
    }

    func testLocalizedAudioBarsRequireTheirFullLayout() throws {
        let resources = try single("____")
        var values: Object = ["ui_browse_properties_scheme_color": "0 1 0", "ui_editor_properties_opacity": 1,
                              "栏的上下限": "0 1", "栏的条数": 32, "栏的间距": 0.1]
        func resolve(_ flags: Object) throws -> Object? {
            let pass: Object = ["constantshadervalues": values, "combos": flags]
            return try WorkshopEffect.resolve(path: path, effect: ["file": path, "passes": [pass]], resources: resources)
        }
        let flags = ["RESOLUTION": 1]
        XCTAssertEqual(try resolve(flags)?["file"] as? String, "effects/audiobars/effect.json")
        XCTAssertNil(try resolve(["UNKNOWN": 1]))
        values["栏的上下限"] = nil
        XCTAssertNil(try resolve(flags))
    }

    func testPairedBlurRequiresBothAxesAndConsistentRouting() throws {
        let x = "materials/" + prefix + "blur_precise_gaussian_x.json"
        let y = "materials/" + prefix + "blur_precise_gaussian_y.json"
        let shader = prefix + "blur_precise_gaussian"
        let layout: [Object] = [["material": x, "target": "scratch"],
                                ["material": y, "bind": [["index": 0, "name": "scratch"], ["index": 1, "name": "input"]]]]
        let material: Object = ["passes": [["shader": shader]]]
        let res = try fixture([x: material, y: material, path: ["fbos": [["name": "scratch"]], "passes": layout]])
        let a: Object = ["constantshadervalues": ["scale": "1 3"]]
        let b: Object = ["constantshadervalues": ["scale": "1 3"], "combos": ["VERTICAL": 1]]
        let output = try WorkshopEffect.resolve(path: path, effect: ["passes": [a, b]], resources: res)
        XCTAssertEqual(output?["file"] as? String, "effects/blur/effect.json")
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: ["passes": [b, a]], resources: res))
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: ["passes": [a]], resources: res))
        let wrong = try fixture([x: material, y: material, path: ["fbos": [["name": "other"]], "passes": layout]])
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: ["passes": [a, b]], resources: wrong))
    }

    func testUnknownCommandsOversizeAndTraversalNeverLoadShaderOrForeignMetadata() throws {
        let res = try single("opacity")
        let pass: Object = ["constantshadervalues": ["alpha": 1]]
        for bad in [["command": "copy"], ["textures": Array(repeating: "x", count: 9)]] as [Object] {
            let update = pass.merging(bad) { _, new in new }
            XCTAssertThrowsError(try WorkshopEffect.resolve(path: path, effect: ["passes": [update]], resources: res))
        }
        let many = ["passes": Array(repeating: pass, count: 17)]
        XCTAssertThrowsError(try WorkshopEffect.resolve(path: path, effect: many, resources: res))
        let missing = "materials/" + prefix + "../opacity.json"
        let other = try fixture([path: ["passes": [["material": missing]]]])
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: ["passes": [pass]], resources: other))
    }

    func testSpectrumIsSilentWithoutHostAndUsesBothStereoChannels() throws {
        let values: Object = ["Bar Color": ["user": "accent", "value": "1 0 0"],
                              "Bar Count": 2, "Bar Spacing": 0.25, "Lower/Upper Bar Bounds": "0 1"]
        let pass: Object = ["constantshadervalues": values, "combos": ["RESOLUTION": 16]]
        let resources = try single("simple_audio_bars")
        let descriptor = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: ["passes": [pass]], resources: resources))
        XCTAssertEqual(descriptor["file"] as? String, "effects/audiobars/effect.json")
        let bars = try WorkshopAudioBars(passes: descriptor.objects("passes", limit: 1),
                                         bindings: Bindings(["accent": "0 1 0"]))
        let input = CIImage(color: .white).cropped(to: CGRect(x: 10, y: 20, width: 128, height: 64))
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        func pixel(_ image: CIImage, x: Int, y: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let silent = try bars.apply(to: input, time: 0, spectrum: [])
        XCTAssertEqual(pixel(silent, x: 40, y: 30), [0, 0, 0, 0])
        var spectrum = [Float](repeating: 0, count: 128)
        for index in 64..<96 { spectrum[index] = 1 }
        let image = try bars.apply(to: input, time: 0, spectrum: spectrum)
        XCTAssertEqual(image.extent, input.extent)
        XCTAssertEqual(pixel(image, x: 40, y: 30), [0, 255, 0, 255])
        XCTAssertEqual(pixel(image, x: 40, y: 70), [0, 0, 0, 0])
        XCTAssertEqual(pixel(image, x: 100, y: 30), [0, 0, 0, 0])
        XCTAssertEqual(pixel(image, x: 74, y: 30), [0, 0, 0, 0])
        XCTAssertThrowsError(try bars.apply(to: input, time: 0, spectrum: [0]))
        spectrum[0] = .nan
        XCTAssertThrowsError(try bars.apply(to: input, time: 0, spectrum: spectrum))
        XCTAssertThrowsError(try bars.apply(to: CIImage(color: .black), time: 0, spectrum: []))
    }

    private func barAlpha(_ image: CIImage, _ x: Int, _ y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return pixel[3]
    }

    func testAudioBarsPreserveChannelPeaksAndFractionalFrequencyCoverage() throws {
        let input = CIImage(color: .black).cropped(to: filterBox)
        func probe(_ flags: Object, count: Int, bin: Int) throws -> CIImage {
            let values: Object = ["Bar Count": count, "Bar Spacing": 0]
            let pass: Object = ["constantshadervalues": values, "combos": flags]
            let bars = try WorkshopAudioBars(passes: [pass], bindings: Bindings([:]))
            var spectrum = [Float](repeating: 0, count: 128)
            spectrum[bin] = 1
            spectrum[64 + bin] = 1
            return try bars.apply(to: input, time: 0, spectrum: spectrum)
        }
        // The default 32-band layout takes the stronger of each pair.
        let upper = try probe([:], count: 32, bin: 63)
        XCTAssertEqual(barAlpha(upper, 63, 61), 255)
        XCTAssertEqual(barAlpha(upper, 60, 61), 0)
        // The second of 24 bars samples 2/3 of the way from band 0
        // to band 1. Smooth interpolation leaves 7/27 of the peak.
        let low = try probe(["RESOLUTION": 16], count: 24, bin: 3)
        XCTAssertEqual(barAlpha(low, 1, 59), 255)
        XCTAssertEqual(barAlpha(low, 4, 15), 255)
        XCTAssertEqual(barAlpha(low, 4, 20), 0)
        XCTAssertEqual(barAlpha(low, 4, 44), 0)
        XCTAssertEqual(barAlpha(low, 7, 12), 0)
    }

    func testLayerEffectKeepsLargeTrackSetsOffTheSwitchStack() {
        // An optional inline control block costs its full stride on every pass,
        // even when absent. The debug switch worker copies several passes while
        // shading the first frame. Keep those values under 4 KiB on arm64.
        XCTAssertLessThanOrEqual(MemoryLayout<LayerEffect>.stride, 4096)
    }

    func testBarPeaksSurviveBandGroupingAndGainBeforeClipping() throws {
        let values: Object = ["Bar Count": 4, "Bar Spacing": 0, "Volume Factor": 0.5,
                              "Lower/Upper Bar Bounds": "0.25 0.6"]
        let bars = try WorkshopAudioBars(passes: [["constantshadervalues": values]], bindings: Bindings([:]))
        let input = CIImage(color: .white).cropped(to: filterBox)
        func output(_ peak: Float) throws -> CIImage {
            var spectrum = [Float](repeating: 0, count: 128)
            spectrum[1] = peak
            spectrum[65] = peak
            return try bars.apply(to: input, time: 0, spectrum: spectrum)
        }
        // A fourfold peak at half gain fills 95% of the available height.
        XCTAssertEqual(barAlpha(try output(1), 8, 54), 0)
        let peak = try output(4)
        XCTAssertEqual(barAlpha(peak, 8, 54), 255)
        XCTAssertEqual(barAlpha(peak, 8, 63), 0)
        XCTAssertEqual(barAlpha(peak, 24, 54), 0)
        XCTAssertEqual(barAlpha(try output(6), 8, 63), 255)
    }

    func testHorizontalBarsStartAtTheTopAndKeepStereoDirection() throws {
        let input = CIImage(color: .white).cropped(to: filterBox)
        func render(_ shape: Int, _ bin: Int) throws -> CIImage {
            let values: Object = ["Bar Count": 4, "Bar Spacing": 0.25]
            let pass: Object = ["constantshadervalues": values, "combos": ["SHAPE": shape]]
            let bars = try WorkshopAudioBars(passes: [pass], bindings: Bindings([:]))
            var spectrum = [Float](repeating: 0, count: 128)
            spectrum[bin] = 1
            return try bars.apply(to: input, time: 0, spectrum: spectrum)
        }
        let left = try render(6, 0)
        XCTAssertEqual(barAlpha(left, 8, 56), 255)
        XCTAssertEqual(barAlpha(left, 8, 8), 0)
        XCTAssertEqual(barAlpha(left, 56, 56), 0)
        let right = try render(6, 64 + 48)
        XCTAssertEqual(barAlpha(right, 56, 8), 255)
        XCTAssertEqual(barAlpha(right, 56, 56), 0)
        XCTAssertEqual(barAlpha(right, 8, 8), 0)
        let upright = try render(0, 0)
        XCTAssertEqual(barAlpha(upright, 8, 8), 255)
        XCTAssertEqual(barAlpha(upright, 56, 8), 0)
    }

    func testAudioBarsRespectPositionStereoAndSourceAlpha() throws {
        let input = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
            .composited(over: CIImage(color: .clear).cropped(to: filterBox))
        let left = [Float](repeating: 1, count: 64) + [Float](repeating: 0, count: 64)
        func alpha(_ shape: Int, _ x: Int, _ y: Int, mask: Bool = false, backdrop: Bool = false) throws -> UInt8 {
            let values: Object = ["Bar Count": 1, "Bar Spacing": 0]
            let pass: Object = ["constantshadervalues": values, "combos": ["SHAPE": shape, "TRANSPARENCY": mask ? 4 : 1]]
            let bars = try WorkshopAudioBars(passes: [pass], bindings: Bindings([:]))
            return barAlpha(try bars.apply(to: input, time: 0, spectrum: left, implicitBackdrop: backdrop), x, y)
        }
        XCTAssertEqual(try alpha(1, 10, 52), 255)
        XCTAssertEqual(try alpha(1, 10, 10), 0)
        // A left-only input extends from center to left or up. A
        // vertical stereo pair instead starts at the upper/lower edges.
        XCTAssertEqual(try alpha(6, 32, 52), 0)
        XCTAssertEqual(try alpha(6, 5, 12), 255)
        XCTAssertEqual(try alpha(7, 5, 32), 255)
        XCTAssertEqual(try alpha(7, 32, 5), 0)
        XCTAssertEqual(try alpha(8, 10, 52), 255)
        XCTAssertEqual(try alpha(8, 52, 52), 0)
        XCTAssertEqual(try alpha(9, 52, 10), 0)
        XCTAssertEqual(try alpha(9, 52, 52), 255)
        XCTAssertEqual(try alpha(9, 52, 52, mask: true), 0)
        XCTAssertEqual(try alpha(9, 52, 52, mask: true, backdrop: true), 255)
        XCTAssertEqual(try alpha(9, 10, 52, mask: true), 255)
    }

    func testSolidOpacityPreservesThePaintedMaskWhenScaled() throws {
        let solid: Object = ["solidlayer": true, "passes": [["shader": "flat"]]]
        let general: Object = ["orthogonalprojection": ["width": 64, "height": 64], "clearcolor": "1 1 1"]
        let pass: Object = ["textures": [NSNull(), "mask.png"], "constantshadervalues": ["alpha": 1]]
        let effect: Object = ["file": "effects/opacity/effect.json", "passes": [pass]]
        let layer: Object = ["image": "solid.json", "size": "64 64", "color": "0 0 0", "effects": [effect]]
        let mask = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 16))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16)))
        let resources = try fixture(["solid.json": solid], images: ["mask.png": mask],
                                    document: ["objects": [layer], "general": general])
        let scene = try SceneComposition(archive: resources.archive)
        let output = try pixels(scene.frame(at: 0, size: filterBox.size, pointer: nil))
        XCTAssertLessThan(output[(32 * 64 + 16) * 4], 10)
        XCTAssertGreaterThan(output[(32 * 64 + 48) * 4], 240)
    }

    func testSolidBarGeneratorKeepsItsBaselineAndGapsWithoutAudioCapture() throws {
        let material = "materials/" + prefix + "simple_audio_bars.json"
        let files: [String: Object] = [
            path: ["passes": [["material": material]]],
            material: ["passes": [["shader": prefix + "simple_audio_bars"]]],
            "solid.json": ["solidlayer": true, "passes": [["shader": "flat"]]]
        ]
        let values: Object = ["Bar Color": "1 1 1", "Bar Count": 4, "Bar Spacing": 0.5,
                              "Lower/Upper Bar Bounds": "0.25 0.75"]
        let pass: Object = ["combos": ["SHAPE": 6], "constantshadervalues": values]
        let effect: Object = ["file": path, "passes": [pass]]
        let layer: Object = ["image": "solid.json", "size": "64 64", "effects": [effect]]
        let general: Object = ["orthogonalprojection": ["width": 64, "height": 64], "clearcolor": "0 0 0"]
        let resources = try fixture(files, document: ["objects": [layer], "general": general])
        let scene = try SceneComposition(archive: resources.archive)
        func render(_ spectrum: [Float], at time: Double) throws -> [UInt8] {
            try pixels(scene.frame(at: time, size: filterBox.size, pointer: nil, spectrum: spectrum))
        }
        let idle = try render([], at: 0)
        XCTAssertEqual(idle, try render(Array(repeating: 0, count: 128), at: 1))
        XCTAssertGreaterThan(idle[(8 * 64 + 32) * 4], 240)
        XCTAssertLessThan(idle[(16 * 64 + 32) * 4], 10)
        XCTAssertLessThan(idle[(8 * 64 + 16) * 4], 10)
        let loud = try render(Array(repeating: 1, count: 128), at: 2)
        XCTAssertGreaterThan(loud[(8 * 64 + 16) * 4], 240)
        let clipped: Object = ["combos": ["SHAPE": 6, "CLIP_LOW": 1], "constantshadervalues": values]
        let bars = try WorkshopAudioBars(passes: [clipped], bindings: Bindings([:]))
        let input = CIImage(color: .white).cropped(to: filterBox)
        XCTAssertEqual(barAlpha(try bars.apply(to: input, time: 0, spectrum: []), 32, 8), 0)
    }

    func testFractionalBarPitchAndContinuousCurve() throws {
        let input = CIImage(color: .white).cropped(to: filterBox)
        let spectrum = [Float](repeating: 1, count: 128)
        let values: Object = ["Bar Count": 2.5, "Bar Spacing": 0.5]
        func probe(_ flags: Object) throws -> CIImage {
            let pass: Object = ["combos": flags, "constantshadervalues": values]
            let bars = try WorkshopAudioBars(passes: [pass], bindings: Bindings([:]))
            return try bars.apply(to: input, time: 0, spectrum: spectrum)
        }
        let bars = try probe([:])
        // 25.6 pixels of pitch puts the last partial bar at the right edge.
        XCTAssertEqual(barAlpha(bars, 53, 10), 0)
        XCTAssertEqual(barAlpha(bars, 62, 10), 255)
        let continuous = try probe(["A_SMOOTH_CURVE": 1, "ANTIALIAS": 1])
        XCTAssertGreaterThan(barAlpha(continuous, 53, 10), 250)
    }

    func testLayerRequestsSpectrumAndRadialBarsRemainBounded() throws {
        let values: Object = ["Bar Color": "0 1 1", "Bar Count": 1_000_000, "Bar Spacing": 0,
                              "Bar Bounds": "0 1", "Circle Start/End Angles": "0 360", "Radius": 1]
        let pass: Object = ["constantshadervalues": values]
        let resources = try single("simple_audio_bars")
        let layer = try XCTUnwrap(LayerEffect(["file": path, "passes": [pass]], bindings: Bindings([:]),
                                             resources: resources))
        XCTAssertTrue(layer.usesSpectrum)
        XCTAssertFalse(layer.isStatic)
        let input = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 128))
        let output = try layer.apply(to: input, time: 0, canvas: input, spectrum: [Float](repeating: 1, count: 128))
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        var bytes = [UInt8](repeating: 0, count: 128 * 4)
        context.render(output, toBitmap: &bytes, rowBytes: bytes.count,
                       bounds: CGRect(x: 0, y: 64, width: 128, height: 1), format: .RGBA8, colorSpace: nil)
        XCTAssertEqual(bytes[64 * 4 + 3], 0)
        XCTAssertGreaterThan(bytes[12 * 4 + 3], 10)
        XCTAssertGreaterThan(bytes[110 * 4 + 3], 10)
    }

    func testColorGradeUsesAuthoredChannelsAndUserOpacity() throws {
        let values: Object = ["Brightness": 0.5, "Channel influence": "1 0 0", "Contrast": 0,
                              "Opacity": ["user": "mix", "value": 1]]
        let pass: Object = ["constantshadervalues": values]
        let resources = try single("color_grading")
        let descriptor = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: ["passes": [pass]], resources: resources))
        XCTAssertEqual(descriptor["file"] as? String, "effects/colorgrading/effect.json")
        let grade = try XCTUnwrap(LayerEffect(["file": path, "passes": [pass]],
                                             bindings: Bindings(["mix": "0.5"]), resources: resources))
        XCTAssertTrue(grade.isStatic)
        XCTAssertFalse(grade.usesSpectrum)
        let input = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.6))
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let result = try grade.apply(to: input, time: 0, canvas: input)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        context.render(result, toBitmap: &pixel, rowBytes: 4, bounds: input.extent, format: .RGBA8, colorSpace: nil)
        XCTAssertEqual(pixel[0], 57, accuracy: 1)
        XCTAssertEqual(Array(pixel.dropFirst()), [102,153,255])
        let invalid: Object = ["constantshadervalues": values, "textures": ["_rt_framebuffer"]]
        XCTAssertThrowsError(try WorkshopColorGrade(passes: [invalid], bindings: Bindings([:]), resources: resources))
    }

    func testColorGradeUsesSameDisplayContrastForLinearMeshUploads() throws {
        let display = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let linear = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let input = CIImage(bitmapData: Data([64, 128, 192, 255]), bytesPerRow: 4, size: CGSize(width: 1, height: 1),
                            format: .RGBA8, colorSpace: display)
        let pass: Object = ["constantshadervalues": ["Contrast": 0.3]]
        let grade = try WorkshopColorGrade(passes: [pass], bindings: Bindings([:]), resources: fixture([:]))
        let output = try grade.apply(to: input, time: 0)
        for working in [display, linear] {
            let context = CIContext(options: [.workingColorSpace: working, .cacheIntermediates: false])
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(output, toBitmap: &bytes, rowBytes: 4, bounds: input.extent, format: .RGBA8, colorSpace: display)
            XCTAssertEqual(bytes[0], 45, accuracy: 1)
            XCTAssertEqual(bytes[1], 128, accuracy: 1)
            XCTAssertEqual(bytes[2], 211, accuracy: 1)
            XCTAssertEqual(bytes[3], 255)
        }
    }

    func testColorGradeAttenuatesTheAdjustmentOnTranslucentPixels() throws {
        let resources = try fixture([:])
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let input = CIImage(color: CIColor(red: 136.0 / 255, green: 1, blue: 0, alpha: 128.0 / 255))
            .cropped(to: bounds)
        for (opacity, expected) in [(1.0, 79), (0.5, 71)] {
            let values: Object = ["Brightness": 0.22, "Contrast": 0.36, "Opacity": opacity]
            let grade = try WorkshopColorGrade(passes: [["constantshadervalues": values]],
                                               bindings: Bindings([:]), resources: resources)
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(try grade.apply(to: input, time: 0), toBitmap: &bytes, rowBytes: 4,
                           bounds: bounds, format: .RGBA8, colorSpace: nil)
            XCTAssertEqual(Int(bytes[0]), expected, accuracy: 1)
            XCTAssertEqual(Int(bytes[1]), 128, accuracy: 1)
            XCTAssertEqual(Int(bytes[3]), 128, accuracy: 1)
        }
    }

    func testColorGradeAppliesExposureBeforeContrastAndDisplayCorrection() throws {
        let resources = try fixture([:])
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        func red(_ level: CGFloat, brightness: Double, contrast: Double, gamma: Double = 2.2) throws -> UInt8 {
            let values: Object = ["Brightness": brightness, "Contrast": contrast, "Channel influence": "1 1 1",
                                  "Corrected display gamma": gamma]
            let pass: Object = ["constantshadervalues": values]
            let grade = try WorkshopColorGrade(passes: [pass], bindings: Bindings([:]), resources: resources)
            let input = CIImage(color: CIColor(red: level, green: level, blue: level))
                .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(try grade.apply(to: input, time: 0), toBitmap: &bytes, rowBytes: 4,
                           bounds: input.extent, format: .RGBA8, colorSpace: nil)
            return bytes[0]
        }
        XCTAssertEqual(try red(0, brightness: 0.5, contrast: 0), 0)
        XCTAssertEqual(try red(0.25, brightness: 0.5, contrast: 0.5), 80, accuracy: 1)
        XCTAssertEqual(try red(64.0 / 255, brightness: 0.09, contrast: 0.24), 56, accuracy: 1)
        XCTAssertEqual(try red(64.0 / 255, brightness: -0.01, contrast: 0.32, gamma: 4.17), 99, accuracy: 1)
        XCTAssertEqual(try red(0.8, brightness: -1, contrast: 0.5), 0)
    }

    func testBlurCompositeRoutingRequiresAlternatingPrivateTargets() throws {
        let names = ["blur_downsample4", "blur_gaussian", "blur_gaussian", "blur_combine"]
        var stages = [Object](), documents = [String: Object]()
        for (i, name) in names.enumerated() {
            let suffix = i == 1 ? "_x" : i == 2 ? "_y" : ""
            let material = "materials/" + prefix + name + suffix + ".json"
            documents[material] = ["passes": [["shader": prefix + name]]]
            let source = ["input", "one", "two", "one"][i]
            var bindings: [Object] = [["index": 0, "name": source]]
            if i == 3 { bindings.append(["index": 2, "name": "input"]) }
            var stage: Object = ["material": material, "bind": bindings]
            if i < 3 { stage["target"] = i == 1 ? "two" : "one" }
            stages.append(stage)
        }
        let scale = ["constantshadervalues": ["scale": "1 2"]]
        let vertical: Object = ["constantshadervalues": ["scale": "1 2"], "combos": ["VERTICAL": 1]]
        let authored: [Object] = [[:], scale, vertical, [:]]
        func resolve() throws -> Object? {
            documents[path] = ["passes": stages, "fbos": [["name": "one"], ["name": "two"]]]
            return try WorkshopEffect.resolve(path: path, effect: ["passes": authored], resources: fixture(documents))
        }
        XCTAssertEqual(try resolve()?["file"] as? String, "effects/blur/effect.json")
        stages[2]["target"] = "two"
        XCTAssertNil(try resolve())
    }

    func testLinearAndCutoutGradientsPreserveLayerBounds() throws {
        let input = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 96, height: 64))
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        func pixel(_ image: CIImage, x: Int, y: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let colors: Object = ["Color 1": "1 0 0", "Color 2": "0 0 1", "Opacity": 1, "Amount": 1]
        let pass: Object = ["constantshadervalues": colors, "combos": ["AXIS": 1]]
        let linear = try XCTUnwrap(LayerEffect(["file": path, "passes": [pass]], bindings: Bindings([:]),
                                              resources: single("gradient_color")))
        XCTAssertTrue(linear.isStatic)
        let shaded = try linear.apply(to: input, time: 0, canvas: input)
        XCTAssertEqual(shaded.extent, input.extent)
        XCTAssertGreaterThan(pixel(shaded, x: 3, y: 30)[0], 225)
        XCTAssertGreaterThan(pixel(shaded, x: 90, y: 30)[2], 225)
        let cutout: Object = ["Cutout Color": "0 0 0", "Cutout Scale": 1, "Cutout Offset": 0.5,
                              "Cutout Alpha": ["user": "shading", "value": 0]]
        let layout: Object = ["file": path, "passes": [["constantshadervalues": cutout]]]
        let vignette = try XCTUnwrap(LayerEffect(layout, bindings: Bindings(["shading": "1"]),
                                                resources: single("cutout_vignette")))
        let result = try vignette.apply(to: input, time: 0, canvas: input)
        XCTAssertEqual(result.extent, input.extent)
        XCTAssertEqual(pixel(result, x: 48, y: 32), [255, 255, 255, 255])
        XCTAssertLessThan(pixel(result, x: 1, y: 1)[0], 30)
        // A quarter of the width from the origin is inside the gentle
        // shoulder. A linear radius ramp would darken it by about 30%.
        XCTAssertGreaterThan(pixel(result, x: 71, y: 32)[0], 250)
        XCTAssertEqual(Int(pixel(result, x: 95, y: 32)[0]), 132, accuracy: 3)
        let inverted: Object = ["Cutout Color": "1 0 0", "Cutout Scale": -1, "Cutout Alpha": 0.5]
        let negative = try WorkshopGradient(passes: [["constantshadervalues": inverted]],
                                            bindings: Bindings([:]), resources: fixture([:]))
        let reversed = try negative.apply(to: input, time: 0)
        XCTAssertEqual(pixel(reversed, x: 48, y: 32), [255, 128, 128, 255])
        XCTAssertEqual(pixel(reversed, x: 1, y: 1), [255, 255, 255, 255])
    }

    func testGlitterRespectsNoiseMaskDensityAndTimeWithoutChangingAlpha() throws {
        let black = CIImage(color: .black).cropped(to: filterBox)
        let white = CIImage(color: .white).cropped(to: filterBox)
        let resources = try fixture([:], images: ["black.png": black, "white.png": white])
        let source = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.5)).cropped(to: filterBox)
        func draw(_ time: Double, speed: Double = 1, density: Double = 1, noise: String = "black.png",
                  mask: String = "white.png", brightness: Double = 1, scale: Double = 0.2,
                  colorKey: String = "color") throws -> [UInt8] {
            let prepare: Object = ["textures": [NSNull(), noise],
                                   "constantshadervalues": ["density": density, "speed": speed]]
            let combine: Object = ["textures": [NSNull(), NSNull(), mask], "combos": ["BLENDMODE": 31],
                                   "constantshadervalues": [colorKey: "1 0 0", "alpha": brightness, "scale": scale]]
            let raw: Object = ["file": "effects/glitter/effect.json", "passes": [prepare, combine]]
            let layer = try XCTUnwrap(LayerEffect(raw, bindings: Bindings([:]), resources: resources))
            XCTAssertEqual(layer.isStatic, speed == 0)
            let result = try layer.apply(to: source, time: time, canvas: source)
            return pixels(result)
        }
        let plain = pixels(source)
        let lit = try draw(0)
        XCTAssertNotEqual(lit, plain)
        XCTAssertEqual(lit, try draw(0, colorKey: "glittercolor"))
        XCTAssertEqual(lit, try draw(0.5, speed: 0))
        XCTAssertNotEqual(lit, try draw(0.5))
        XCTAssertNotEqual(lit, try draw(0, noise: "white.png"))
        XCTAssertNotEqual(lit, try draw(0, scale: 0.4))
        XCTAssertEqual(plain, try draw(0, brightness: 0))
        XCTAssertEqual(plain, try draw(0, mask: "black.png"))
        let sparse = try draw(0, density: 0.1)
        XCTAssertLessThan(sparse.filter { $0 > 0 }.count, lit.filter { $0 > 0 }.count)
        XCTAssertTrue(lit.indices.allSatisfy { $0 % 4 == 0 || lit[$0] == plain[$0] })
    }

    func testGlitterRejectsUnexpectedPassesAndBindings() {
        XCTAssertThrowsError(try SurfaceGlitter.layout([[:]]))
        XCTAssertThrowsError(try SurfaceGlitter.layout([[:], ["bind": []]]))
        XCTAssertThrowsError(try SurfaceGlitter.layout([["target": "_rt_fake"], [:]]))
        XCTAssertThrowsError(try SurfaceGlitter.layout([[:], ["textures": [NSNull(), "wrong.png"]]]))
        XCTAssertThrowsError(try SurfaceGlitter.layout([["textures": [NSNull(), "_rt_texture"]], [:]]))
    }

    func testStockCombinePassesRecognizeOnlyTheirOwnSourceSampler() throws {
        let resources = try fixture([:], images: ["mask.png": splitImage])
        let bindings = try Bindings([:])
        func load(_ kind: String, token: String, id: Int? = 7, wrongSlot: Bool = false) throws -> LayerEffect {
            let blur = kind == "blur"
            let slots: [Any] = blur ? [NSNull(), "mask.png", token] : [NSNull(), token]
            var passes = [Object](repeating: [:], count: blur ? 4 : 3)
            passes[wrongSlot ? 0 : passes.count - 1] = ["textures": slots]
            let raw: Object = ["file": "effects/\(kind)/effect.json", "passes": passes]
            let layer = try LayerEffect(raw, bindings: bindings, resources: resources, layerID: id)
            return try XCTUnwrap(layer)
        }
        for kind in ["cursorripple", "blur"] {
            for bank in ["a", "b"] {
                let layer = try load(kind, token: "_rt_imageLayerComposite_7_" + bank)
                XCTAssertNil(layer.referenceID)
                let result = try layer.apply(to: splitImage, time: 0, canvas: splitImage)
                XCTAssertEqual(result.extent, filterBox)
                if kind == "cursorripple" { XCTAssertEqual(pixels(result), pixels(splitImage)) }
            }
            let token = "_rt_imageLayerComposite_7_a"
            XCTAssertThrowsError(try load(kind, token: token, id: nil))
            XCTAssertThrowsError(try load(kind, token: token, id: 8))
            XCTAssertThrowsError(try load(kind, token: token, wrongSlot: true))
            XCTAssertThrowsError(try load(kind, token: "_rt_fullframebuffer"))
        }
    }

    func testEnlargedQuarterBlurMovesItsSamplingGridWithTheLayer() throws {
        let path = "models/util/composelayer.json"
        let capture: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        let material: Object = ["passes": [capture]]
        let general: Object = ["orthogonalprojection": ["width": 64, "height": 64]]
        let pass: Object = ["constantshadervalues": ["scale": "0 0"]]
        let blur: Object = ["file": "effects/blur/effect.json", "passes": [Object(), pass, pass, Object()]]
        let base = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
            .composited(over: CIImage(color: .black).cropped(to: filterBox))
        func sample(_ x: Int) throws -> Int {
            let layer: Object = ["image": path, "size": "16 16", "scale": "8 8", "origin": "\(x) 32",
                                 "copybackground": true, "effects": [blur]]
            let objects: [Object] = [["image": "base.png", "size": "64 64"], layer]
            let resources = try fixture([path: material], images: ["base.png": base],
                                        document: ["objects": objects, "general": general])
            let scene = try SceneComposition(archive: resources.archive)
            let result = try scene.frame(at: 0, size: filterBox.size, pointer: nil)
            return Int(pixels(result)[(32 * 64 + 16) * 4])
        }
        XCTAssertGreaterThan(try sample(32), try sample(48) + 20)
    }

    func testBlendRotationUsesTopDownTextureCoordinates() throws {
        let base = CIImage(color: .black).cropped(to: filterBox)
        let top = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 32, width: 64, height: 32))
            .composited(over: CIImage(color: .blue).cropped(to: filterBox))
        let resources = try fixture([:], images: ["overlay.png": top])
        let pass: Object = ["textures": [NSNull(), "overlay.png"], "combos": ["TRANSFORMUV": 1],
                            "constantshadervalues": ["blendangle": Double.pi / 2]]
        let effect = try SurfaceEffect(kind: .blend, passes: [pass], bindings: Bindings([:]), resources: resources)
        let result = try pixels(effect.apply(to: base, time: 0, spectrum: [], pointer: .zero, previousLayers: [:]))
        XCTAssertGreaterThan(result[4 * (32 * 64 + 16)], 240)
        XCTAssertLessThan(result[4 * (32 * 64 + 48)], 10)
    }

    func testXRayUsesSpriteDiameterAndPreservesSourceCoverage() throws {
        let base = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.5)).cropped(to: filterBox)
        let red = CIImage(color: .red).cropped(to: filterBox)
        let black = CIImage(color: .black).cropped(to: filterBox)
        let square = CIImage(color: .white).cropped(to: filterBox.insetBy(dx: 16, dy: 16)).composited(over: black)
        let resources = try fixture([:], images: ["sprite.png": square, "off.png": black])
        func draw(sprite: String, mask: String = "") throws -> [UInt8] {
            let pass: Object = ["textures": [NSNull(), "_rt_imageLayerComposite_8_a", sprite, mask],
                                "constantshadervalues": ["size": 0.5]]
            let raw: Object = ["file": "effects/xray/effect.json", "passes": [pass]]
            let layer = try XCTUnwrap(LayerEffect(raw, bindings: Bindings([:]), resources: resources))
            XCTAssertTrue(layer.usesXRay)
            let result = try layer.apply(to: base, time: 0, canvas: black, pointer: CGPoint(x: 0.25, y: 0.5),
                                         previousLayers: [8: red])
            return pixels(result)
        }
        let squarePixels = try draw(sprite: "sprite.png")
        let center = (32 * 64 + 16) * 4
        XCTAssertEqual(Int(squarePixels[center]), 128, accuracy: 2)
        XCTAssertEqual(Int(squarePixels[center + 3]), 128, accuracy: 2)
        XCTAssertEqual(squarePixels[center + 9 * 4], 0)
        XCTAssertEqual(try draw(sprite: "sprite.png", mask: "off.png")[center], 0)
        let halo = try draw(sprite: "")
        XCTAssertGreaterThan(halo[center + 9 * 4], 80)
        XCTAssertEqual(halo[center + 17 * 4], 0)
    }

    func testXRayProjectsOffCenterPointerIntoCroppedLayer() throws {
        let output = CGSize(width: 1920, height: 1080)
        let layer = CGSize(width: 2400, height: 1800)
        let matrix = CGAffineTransform(a: 0.8, b: 0, c: 0, d: 0.8, tx: 960, ty: 540)
        let point = try XCTUnwrap(WorkshopRipple.project(CGPoint(x: 0.25, y: 0), output: output, matrix: matrix,
            size: layer, pivot: CGPoint(x: 0.5, y: 0.5), clipToLayer: false))
        XCTAssertEqual(point.x, 0.25, accuracy: 0.0001)
        XCTAssertEqual(point.y, 0.875, accuracy: 0.0001)
        let outside = WorkshopRipple.project(.zero, output: output, matrix: matrix,
            size: layer, pivot: .zero, clipToLayer: false)
        XCTAssertEqual(outside?.x, -0.5)
        XCTAssertNil(WorkshopRipple.project(.zero, output: output, matrix: matrix, size: layer, pivot: .zero))
    }

    func testStockGradientRevealsHiddenLayerThroughSeparateRampAndOpacity() throws {
        let black = CIImage(color: .black).cropped(to: filterBox)
        let white = CIImage(color: .white).cropped(to: filterBox)
        let red = CIImage(color: .red).cropped(to: filterBox)
        let ramp = black.cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64)).composited(over: white)
        let resources = try fixture([:], images: ["ramp.png": ramp, "zero.png": black])
        func make(mask: String = "", source: String = "_rt_imageLayerComposite_8_a") throws -> LayerEffect {
            let pass: Object = ["textures": [NSNull(), source, "ramp.png", mask],
                                "constantshadervalues": ["gradientscale": 0.05, "multiply": 0.5]]
            let raw: Object = ["file": "effects/blendgradient/effect.json", "passes": [pass]]
            let layer = try LayerEffect(raw, bindings: Bindings([:]), resources: resources, layerID: 3)
            return try XCTUnwrap(layer)
        }
        let layer = try make()
        XCTAssertEqual(layer.referenceID, 8)
        XCTAssertThrowsError(try layer.apply(to: black, time: 0, canvas: black))
        let result = try layer.apply(to: black, time: 0, canvas: black, previousLayers: [8: red])
        XCTAssertEqual(pixels(result)[16 * 4], 255)
        XCTAssertEqual(pixels(result)[48 * 4], 0)
        let off = try make(mask: "zero.png").apply(to: black, time: 0, canvas: black, previousLayers: [8: red])
        XCTAssertEqual(pixels(off), pixels(black))
        XCTAssertThrowsError(try make(source: "_rt_imageLayerComposite_8_c"))
    }

    func testGradientOverlayUsesOnlyLocalTexturesAndRespectsRamp() throws {
        let bounds = CGRect(x: 0, y: 0, width: 48, height: 64)
        let color = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: bounds)
        let white = CIImage(color: .white).cropped(to: bounds)
        let black = CIImage(color: .black).cropped(to: bounds)
        let ramp = black.cropped(to: CGRect(x: 0, y: 0, width: 24, height: 64)).composited(over: white)
        let res = try fixture([:], images: ["red.png": color, "mask.png": white, "ramp.png": ramp])
        let values: Object = ["multiply": 0.5, "gradientscale": 0.1, "alpha": 1]
        let pass: Object = ["constantshadervalues": values, "textures": [NSNull(), "red.png", "mask.png", "ramp.png"]]
        let gradient = try WorkshopGradient(passes: [pass], bindings: Bindings([:]), resources: res)
        XCTAssertTrue(gradient.isStatic)
        let image = try gradient.apply(to: black, time: 0)
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        var bytes = [UInt8](repeating: 0, count: 48 * 4)
        context.render(image, toBitmap: &bytes, rowBytes: bytes.count,
                       bounds: CGRect(x: 0, y: 32, width: 48, height: 1), format: .RGBA8, colorSpace: nil)
        XCTAssertGreaterThan(bytes[10 * 4], 245)
        XCTAssertLessThan(bytes[40 * 4], 10)
        let bad: Object = ["constantshadervalues": values, "textures": [NSNull(), "_rt_fullframebuffer"]]
        XCTAssertThrowsError(try WorkshopGradient(passes: [bad], bindings: Bindings([:]), resources: res))
    }

    func testSunCanFollowPointerWithoutTextureOrExternalProgram() throws {
        // A half turn makes the pointer move the disc as well as the ghosts.
        let values: Object = ["Position offset": "2.5 2.5", "Color": "1 1 1", "Opacity": 1,
                              "Scale": 1.5625, "angle": Double.pi, "Sun Scale": 48, "pointerspeed": 1]
        let spec: Object = ["file": path, "passes": [["constantshadervalues": values, "combos": ["LENS": 0]]]]
        let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: single("lens_flare_sun")))
        XCTAssertFalse(layer.isStatic)
        let input = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 64))
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        func red(_ x: Double) throws -> UInt8 {
            let image = try layer.apply(to: input, time: 0, canvas: input, pointer: CGPoint(x: x, y: 0.5))
            XCTAssertEqual(image.extent, input.extent)
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 64, y: 32, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes[0]
        }
        XCTAssertGreaterThan(try red(0.5), try red(0.95))
    }

    func testSunOffsetAndFalloffUseTheLayerHeight() throws {
        // At 64 pixels high this scale yields two optical units per
        // normalized coordinate. The peak falls at (1/4, 1/4) from the top.
        let values: Object = ["Position offset": "0.5 0.5", "Color": "1 1 1", "Opacity": 1,
                              "Scale": 0.78125, "Sun Scale": 32, "pointerspeed": 0]
        let spec: Object = ["file": path, "passes": [["constantshadervalues": values, "combos": ["LENS": 0]]]]
        let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: single("lens_flare_sun")))
        let input = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 64))
        let image = try layer.apply(to: input, time: 0, canvas: input)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        func red(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes[0]
        }
        XCTAssertGreaterThan(red(32, 48), 160)
        let small = input.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
        let reduced = try layer.apply(to: small, time: 0, canvas: small, artworkSize: input.extent.size)
        XCTAssertGreaterThan(pixels(reduced)[4 * (39 * 64 + 16)], 140)
        XCTAssertLessThan(red(64, 32), 24)
        XCTAssertLessThan(red(96, 40), red(64, 32))
        let off: Object = ["file": path, "passes": [["constantshadervalues": values,
                                                     "combos": ["LENS": 1, "SUN": 1]]]]
        let disabled = try XCTUnwrap(LayerEffect(off, bindings: Bindings([:]), resources: single("lens_flare_sun")))
        let muted = try disabled.apply(to: input, time: 0, canvas: input)
        XCTAssertLessThan(pixels(muted)[4 * (48 * 64 + 32)], 10)
    }

    func testMotionBlurRateWeightsTheIncomingEdgeWithoutLosingFineDetail() throws {
        let resources = try fixture([:])
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 1024, height: 64))
        let line = CIImage(color: .white).cropped(to: CGRect(x: 31, y: 0, width: 1, height: 64))
            .composited(over: black)
        let point = 4 * (32 * 64 + 31)
        for (rate, expected) in [(0.3, 77), (0.8, 204), (1.0, 255)] {
            let pass: Object = ["constantshadervalues": ["rate": rate]]
            let blur = try TemporalBlur([pass, [:]], bindings: Bindings([:]), resources: resources)
            _ = try blur.apply(to: black, at: 0)
            let incoming = pixels(try blur.apply(to: line, at: 1.0 / 60))
            XCTAssertEqual(Int(incoming[point]), expected, accuracy: 1)
            let outgoing = pixels(try blur.apply(to: black, at: 2.0 / 60))
            XCTAssertEqual(Int(outgoing[point]), Int((Double(expected) * (1 - rate)).rounded()), accuracy: 1)
            XCTAssertEqual(outgoing[point - 4], 0)
            XCTAssertEqual(outgoing[point + 4], 0)
        }
    }

    func testTemporalShineRespectsSharedSourceAndDimensionLimits() throws {
        let sampling = SceneLayerSampling()
        let source = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let fitted = CGRect(x: 0, y: 0, width: 2880, height: 1620)
        let before = sampling.available
        let low = try XCTUnwrap(SceneSampling(tier: .low, maximumDimension: 2048, samples: 1))
        XCTAssertFalse(sampling.reserveTemporalShine(source, target: fitted, stages: 3, quality: low))
        XCTAssertFalse(sampling.reserveTemporalShine(source, target: fitted, stages: .max, quality: .standard))
        XCTAssertTrue(sampling.reserveTemporalShine(source, target: fitted, stages: 3, quality: .standard))
        XCTAssertEqual(before - sampling.available, (3840 * 2160 - 2880 * 1620) * 3)
        XCTAssertFalse(sampling.reserveTemporalShine(source, target: fitted, stages: 1, quality: .standard))
    }

    func testSevenPassDepthMaskSetsApertureAndPreservesFocus() throws {
        let black = CIImage(color: .black).cropped(to: filterBox)
        let gray = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25)).cropped(to: filterBox)
        let input = CIImage(color: .white).cropped(to: CGRect(x: 32, y: 0, width: 32, height: 64))
            .composited(over: black)
        let resources = try fixture([:], images: ["focus.png": black, "depth.png": gray])
        func render(_ mask: String, aperture: Double = 2.74, highlights: Double = 0,
                    screen: Double = 64) throws -> [UInt8] {
            let values: Object = ["Aperture": aperture, "Gamma": 1, "Highlights": highlights]
            let pass: Object = ["textures": [NSNull(), mask], "constantshadervalues": values,
                                "combos": ["PRECISE": 1]]
            let lens = try WorkshopLens(passes: [pass], bindings: Bindings([:]), resources: resources)
            return pixels(try lens.apply(to: input, time: 0, pointer: .zero, canvasScale: 1, viewportHeight: screen))
        }
        XCTAssertTrue(try render("focus.png") == pixels(input))
        XCTAssertTrue(try render("depth.png", aperture: 0) == pixels(input))
        let edge = 4 * (32 * 64 + 31)
        let blurred = try render("depth.png")
        // A quarter-strength depth map softens both sides of the edge.
        // Mixing a sharp edge over a uniform blur would leave a visible step.
        XCTAssertEqual(Int(blurred[edge]), 115, accuracy: 15)
        XCTAssertEqual(Int(blurred[edge + 4]), 142, accuracy: 15)
        XCTAssertLessThan(blurred[edge - 12 * 4], 5)
        XCTAssertLessThan(try render("depth.png", aperture: 0.5)[edge], blurred[edge])
        // At half the viewport size the same kernel covers twice as many input pixels.
        let reduced = try render("depth.png", screen: 32)
        XCTAssertGreaterThan(reduced[edge - 5 * 4], blurred[edge - 5 * 4])
        XCTAssertGreaterThan(try render("depth.png", highlights: 1)[edge], blurred[edge])
    }

    func testSevenPassBokehKeepsAdditionalBlurAndScalesWithCanvas() throws {
        let names = ["downsample", "coc", "gaussian_precise_x", "gaussian_precise_y", "bokeh", "gaussian_x", "gaussian_y"]
        let outputs = ["small", "depth", "fullX", "fullY", "light", "small"]
        let edges: [[(Int, String)]] = [
            [(0, "in")], [(0, "small")], [(0, "in"), (2, "depth")],
            [(0, "fullX"), (1, "in"), (2, "depth")], [(0, "small"), (1, "depth")],
            [(0, "light"), (2, "depth")], [(0, "small"), (1, "fullY"), (2, "depth")]
        ]
        var docs = [String: Object](), stages = [Object]()
        for (i, name) in names.enumerated() {
            let material = "materials/" + prefix + name + ".json"
            let shader = name.hasPrefix("gaussian") ? "gaussian" : name
            docs[material] = ["passes": [["shader": prefix + shader]]]
            let bindings: [Object] = edges[i].map { ["index": $0.0, "name": $0.1] }
            var stage: Object = ["material": material, "bind": bindings]
            if i < outputs.count { stage["target"] = outputs[i] }
            stages.append(stage)
        }
        docs[path] = ["fbos": outputs.prefix(5).map { ["name": $0] }, "passes": stages]
        let resources = try fixture(docs)
        let values: Object = ["Aperture": 1, "Gamma": 1]
        let final: Object = ["constantshadervalues": ["Opacity": 1], "combos": ["VERTICAL": 1]]
        let passes: [Object] = [[:], [:], [:], [:], ["constantshadervalues": values], [:], final]
        let resolved = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: ["file": path, "passes": passes],
                                                           resources: resources))
        let lens = try WorkshopLens(passes: XCTUnwrap(resolved["passes"] as? [Object]),
                                    bindings: Bindings([:]), resources: resources)
        let basic = try WorkshopLens(passes: [["constantshadervalues": values]],
                                     bindings: Bindings([:]), resources: resources)
        let black = CIImage(color: .black).cropped(to: filterBox)
        let input = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64)).composited(over: black)
        func sample(_ lens: WorkshopLens, _ scale: Double) throws -> UInt8 {
            let output = try lens.apply(to: input, time: 0, pointer: .zero, canvasScale: scale)
            return pixels(output)[4 * (32 * 64 + 34)]
        }
        XCTAssertGreaterThan(try sample(lens, 1), try sample(basic, 1))
        XCTAssertLessThan(try sample(lens, 0.5), try sample(lens, 1))
    }

    func testSevenPassBokehWithoutMaskUsesFullDepthAndPreservesHighlights() throws {
        let white = CIImage(color: .white).cropped(to: filterBox)
        let resources = try fixture([:], images: ["white.png": white])
        let black = CIImage(color: .black).cropped(to: filterBox)
        let input = white.cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64)).composited(over: black)
        func sample(masked: Bool, highlights: Double) throws -> UInt8 {
            var pass: Object = ["combos": ["PRECISE": 1],
                                "constantshadervalues": ["Aperture": 1, "Highlights": highlights]]
            if masked { pass["textures"] = [NSNull(), "white.png"] }
            let lens = try WorkshopLens(passes: [pass], bindings: Bindings([:]), resources: resources)
            let output = try lens.apply(to: input, time: 0, pointer: .zero, canvasScale: 1, viewportHeight: 64)
            return pixels(output)[4 * (32 * 64 + 34)]
        }
        let bright = try sample(masked: false, highlights: 1)
        XCTAssertEqual(bright, try sample(masked: true, highlights: 1), accuracy: 1)
        XCTAssertGreaterThan(bright, try sample(masked: false, highlights: 0))
    }

    func testDepthOfFieldCollapsesOnlyKnownPassLayoutAndSoftensEdges() throws {
        let names = ["downsample", "coc", "bokeh_blur", "gaussian_x", "gaussian_y"]
        let edges: [[(Int, String)]] = [[(0, "in")], [(0, "in")], [(0, "small"), (1, "depth")],
                                       [(0, "light"), (2, "depth")], [(0, "small"), (1, "in"), (2, "depth")]]
        let destinations = ["small", "depth", "light", "small"]
        var stages = [Object](), docs = [String: Object]()
        for (i, name) in names.enumerated() {
            let material = "materials/" + prefix + name + ".json"
            docs[material] = ["passes": [["shader": prefix + (i >= 3 ? "gaussian" : name)]]]
            let bindings: [Object] = edges[i].map { ["index": $0.0, "name": $0.1] }
            var stage: Object = ["material": material, "bind": bindings]
            if i < destinations.count { stage["target"] = destinations[i] }
            stages.append(stage)
        }
        let properties: Object = ["Strength": 1, "Highlight factor (gamma)": 1]
        let final: Object = ["constantshadervalues": ["Opacity": 1], "combos": ["VERTICAL": 1]]
        let passes: [Object] = [[:], [:], ["constantshadervalues": properties], [:], final]
        let definition: Object = ["fbos": destinations.prefix(3).map { ["name": $0] }, "passes": stages]
        docs[path] = definition
        let resources = try fixture(docs)
        let effect: Object = ["file": path, "passes": passes]
        let layer = try XCTUnwrap(LayerEffect(effect, bindings: Bindings([:]), resources: resources))
        XCTAssertTrue(layer.isStatic)
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let input = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64)).composited(over: black)
        let image = try layer.apply(to: input, time: 0, canvas: input)
        XCTAssertEqual(image.extent, input.extent)
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 33, y: 32, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        XCTAssertGreaterThan(bytes[0], 0)
        XCTAssertLessThan(bytes[0], 255)
        stages[4]["bind"] = [["index": 0, "name": "unknown"]]
        var invalid = definition
        invalid["passes"] = stages
        docs[path] = invalid
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: effect, resources: fixture(docs)))
    }
}

extension WorkshopEffectTests {
    private var filterBox: CGRect { CGRect(x: 0, y: 0, width: 64, height: 64) }

    private func pixels(_ image: CIImage) -> [UInt8] {
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        var bytes = [UInt8](repeating: 0, count: 64 * 64 * 4)
        context.render(image, toBitmap: &bytes, rowBytes: 64 * 4, bounds: filterBox, format: .RGBA8, colorSpace: nil)
        return bytes
    }

    private var splitImage: CIImage {
        // Midtones leave headroom to measure sharpening and highlight rolloff.
        let red = CIImage(color: CIColor(red: 0.85, green: 0.1, blue: 0.15))
        let gray = CIImage(color: CIColor(red: 0.7, green: 0.7, blue: 0.7))
        return red.cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
            .composited(over: gray.cropped(to: filterBox))
    }

    func testPlaneScrollRequiresAnUnmaskedSingleRepeatAndValidProjection() throws {
        let resources = try fixture([:], images: ["mask.png": splitImage])
        func effect(_ name: String, _ controls: Object, masked: Bool = false) throws -> LayerEffect {
            var pass: Object = ["constantshadervalues": controls]
            if masked { pass["textures"] = [NSNull(), "mask.png"] }
            let spec: Object = ["file": "effects/\(name)/effect.json", "passes": [pass]]
            return try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: resources))
        }
        let controls: Object = ["speedx": 0.5, "speedy": 0.25]
        let scroll = try effect("scroll", controls)
        let perspective = try effect("perspective", ["point0": "0.1 0", "point1": "0.9 0",
                                                     "point2": "1 1", "point3": "0 1"])
        let phase = try XCTUnwrap(LayerEffect.planeScroll([scroll, perspective], at: 2))
        XCTAssertEqual(phase.phase, SIMD2(0.5, -0.125))
        XCTAssertNotNil(phase.projection)
        XCTAssertNil(try LayerEffect.planeScroll([effect("scroll", controls, masked: true)], at: 1))
        XCTAssertNil(LayerEffect.planeScroll([perspective, scroll], at: 2))
        XCTAssertNil(LayerEffect.planeScroll([scroll, scroll], at: 2))
    }

    func testSwingPinsTheFarSideOfItsAxisAndMovesTheSelectedBand() throws {
        let controls: Object = ["point0": "0 0.5", "point1": "1 0.5", "amount": 0.6,
                                "phase": 0.25, "center": 0, "size": 0.4, "feather": 0.01]
        let spec: Object = ["file": "effects/swing/effect.json", "passes": [["constantshadervalues": controls]]]
        let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: fixture([:])))
        let before = pixels(splitImage)
        let after = try pixels(layer.apply(to: splitImage, time: 0, canvas: splitImage))
        func red(_ y: Int, _ data: [UInt8]) -> UInt8 { data[4 * (64 * (63 - y) + 30)] }
        XCTAssertEqual(red(50, before), red(50, after), accuracy: 2)
        XCTAssertEqual(red(2, before), red(2, after), accuracy: 2)
        XCTAssertLessThan(red(16, after), red(16, before) - 20)
    }

    func testLightBloomGatesChannelsAndAttenuatesBrightness() throws {
        let resources = try fixture([:])
        let input = CIImage(color: CIColor(red: 0.8, green: 0.5, blue: 0.1)).cropped(to: filterBox)
        func sample(_ damping: Double) throws -> [UInt8] {
            let params: Object = ["radius": 3, "gamma": 2, "threshold": 0.7, "strength": 1, "damping": damping]
            let filter = try WorkshopFilter(name: "lightbloom", passes: [["constantshadervalues": params]],
                                            bindings: Bindings([:]), resources: resources)
            return try pixels(filter.apply(to: input, time: 0, pointer: .zero, spectrum: [], canvas: input))
        }
        let original = pixels(input), lit = try sample(1), dim = try sample(0.5)
        XCTAssertGreaterThan(Int(lit[0]) - Int(original[0]), 20)
        XCTAssertGreaterThan(lit[0], dim[0])
        XCTAssertGreaterThan(dim[0], original[0])
        XCTAssertEqual(lit[1], original[1], accuracy: 1)
        XCTAssertEqual(lit[2], original[2], accuracy: 1)
        XCTAssertEqual(try sample(0), original)
    }

    func testPyramidBloomUsesRadiusForExposureAndSpread() throws {
        let resources = try fixture([:])
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: filterBox)
        func render(_ input: CIImage, radius: Double) throws -> CIImage {
            let params: Object = ["radius": radius, "threshold": 0.14, "gamma": 1.74, "strength": 0.81]
            let bloom = try WorkshopFilter(name: "pyramidbloom", passes: [["constantshadervalues": params]],
                                           bindings: Bindings([:]), resources: resources)
            return try bloom.apply(to: input, time: 0, pointer: .zero, spectrum: [], canvas: input)
        }
        XCTAssertEqual(try pixels(render(gray, radius: 0)), pixels(gray))
        XCTAssertEqual(Int(try pixels(render(gray, radius: 1))[0]), 145, accuracy: 3)
        XCTAssertEqual(Int(try pixels(render(gray, radius: 4))[0]), 197, accuracy: 3)

        // Sample 36 and 64 pixels outside a 64-pixel white bar.
        let image = CIImage(color: .white).cropped(to: CGRect(x: 64, y: 0, width: 64, height: 64))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 192, height: 64)))
        let line = try pixels(render(image, radius: 4))
        XCTAssertEqual(Int(line[28 * 4]), 58, accuracy: 8)
        XCTAssertEqual(Int(line[0]), 18, accuracy: 6)
    }

    func testBloomPreservesCutoutCoverageAndSpreadsLight() throws {
        let resources = try fixture([:])
        let edge = CIImage(color: CIColor(red: 0.6, green: 0.6, blue: 0.6, alpha: 0.5))
        let input = splitImage.cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
            .composited(over: edge.cropped(to: CGRect(x: 32, y: 0, width: 8, height: 64)))
            .composited(over: CIImage(color: .clear).cropped(to: filterBox))
        let original = pixels(input)
        for kind in ["lightbloom", "pyramidbloom"] {
            let params: Object = ["radius": 4, "threshold": 0.1, "strength": 0.25]
            let filter = try WorkshopFilter(name: kind, passes: [["constantshadervalues": params]],
                                            bindings: Bindings([:]), resources: resources)
            let lit = try pixels(filter.apply(to: input, time: 0, pointer: .zero, spectrum: [], canvas: input))
            for column in [10, 32, 39, 40, 42, 63] {
                let alpha = column * 4 + 3
                XCTAssertEqual(lit[alpha], original[alpha], accuracy: 1, kind)
            }
            if kind == "pyramidbloom" {
                XCTAssertGreaterThan(Int(lit[0]) - Int(original[0]), 14)
            }
        }
    }

    func testDepthOfFieldScalesProjectRadiusBeforeCapping() throws {
        let resources = try fixture([:])
        func blurred(_ aperture: Double, scale: Double = 1) throws -> [UInt8] {
            let pass: Object = ["constantshadervalues": ["Aperture": aperture]]
            let effect: Object = ["file": "effects/depthoffield/effect.json", "passes": [pass]]
            let layer = try XCTUnwrap(LayerEffect(effect, bindings: Bindings([:]), resources: resources))
            return try pixels(layer.apply(to: splitImage, time: 0, canvas: splitImage, canvasScale: scale))
        }
        let native = try blurred(1)
        XCTAssertNotEqual(try blurred(1, scale: 0.25), native)
        XCTAssertEqual(try blurred(4, scale: 0.25), native)
        XCTAssertEqual(try blurred(0.5, scale: 2), native)
        XCTAssertEqual(try blurred(4), try blurred(4, scale: 2))
        XCTAssertThrowsError(try blurred(1, scale: .infinity))
    }

    func testDepthPlaneIsIndependentOfPointerCenter() throws {
        let resources = try fixture([:], images: ["depth.png": CIImage(color: .white).cropped(to: filterBox)])
        func render(_ center: Double, eye: CGPoint? = nil, quality: Int = 1) throws -> [UInt8] {
            let pass: Object = ["textures": [NSNull(), "depth.png"], "combos": ["QUALITY": quality],
                                "constantshadervalues": ["sens": 1, "scale": "1 1", "center": center]]
            let description: Object = ["file": "effects/depthparallax/effect.json", "passes": [pass]]
            let effect = try XCTUnwrap(LayerEffect(description, bindings: Bindings([:]), resources: resources))
            return try pixels(effect.apply(to: splitImage, time: 0, canvas: splitImage,
                                           pointer: .zero, parallaxPointer: eye))
        }
        let middle = CGPoint(x: 0.5, y: 0.5)
        let baseline = try render(0, eye: middle)
        XCTAssertEqual(try render(0.3, eye: middle), baseline)
        XCTAssertEqual(try render(1, eye: middle, quality: 2), baseline)
        XCTAssertNotEqual(try render(1), baseline)
        XCTAssertNotEqual(try render(1, quality: 0), baseline)
    }

    private func redChannel(_ image: CIImage, x: Int, y: Int) -> UInt8 {
        let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return bytes[0]
    }

    func testDepthCameraUsesProjectedTravelOnBothAxes() throws {
        let resources = try fixture([:], images: ["near.png": CIImage(color: .white).cropped(to: filterBox)])
        let corner = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let input = corner.composited(over: CIImage(color: .black).cropped(to: filterBox))
        let values: Object = ["sens": 1, "scale": "1 1", "center": 1]
        let pass: Object = ["constantshadervalues": values, "textures": [NSNull(), "near.png"],
                            "combos": ["QUALITY": 2]]
        let effect: Object = ["file": "effects/depthparallax/effect.json", "passes": [pass]]
        let layer = try XCTUnwrap(LayerEffect(effect, bindings: Bindings([:]), resources: resources))
        // The camera has already applied its configured mouse influence.
        let output = try layer.apply(to: input, time: 0, canvas: input, parallaxPointer: CGPoint(x: 0.75, y: 0.75))
        XCTAssertGreaterThan(redChannel(output, x: 29, y: 29), 200)
        XCTAssertLessThan(redChannel(output, x: 31, y: 29), 30)
        XCTAssertLessThan(redChannel(output, x: 29, y: 31), 30)
        let full = try layer.apply(to: input, time: 0, canvas: input, parallaxPointer: CGPoint(x: 1, y: 1))
        XCTAssertLessThan(redChannel(full, x: 29, y: 29), 30)
        XCTAssertGreaterThan(redChannel(full, x: 27, y: 27), 200)
    }

    func testIrisMovementUsesSmallSignedImageOffsets() throws {
        let values: Object = ["cursorscale": "-1 -1", "cursorscalelimit": "1 1", "cursorscalemultiplier": "1 1"]
        let filter = try WorkshopFilter(name: "irismovement", passes: [["constantshadervalues": values]],
                                        bindings: Bindings([:]), resources: fixture([:]))
        let box = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let spot = CIImage(color: .red).cropped(to: CGRect(x: 30, y: 30, width: 1, height: 1))
        let input = spot.composited(over: CIImage(color: .black).cropped(to: box))
        let output = try filter.apply(to: input, time: 0, pointer: CGPoint(x: 1, y: 0), spectrum: [], canvas: input)
        XCTAssertGreaterThan(redChannel(output, x: 29, y: 31), 200)
        XCTAssertLessThan(redChannel(output, x: 30, y: 30), 30)
    }

    func testReversedReliefKeepsNearPlaneCameraFraming() throws {
        let resources = try fixture([:], images: ["near.png": CIImage(color: .white).cropped(to: filterBox)])
        let stripe = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 64))
        let input = stripe.composited(over: CIImage(color: .black).cropped(to: filterBox))
        let values: Object = ["sens": -1, "scale": "1 1", "center": 0.5]
        let pass: Object = ["constantshadervalues": values, "textures": [NSNull(), "near.png"]]
        let effect: Object = ["file": "effects/depthparallax/effect.json", "passes": [pass]]
        let layer = try XCTUnwrap(LayerEffect(effect, bindings: Bindings([:]), resources: resources))
        let output = try pixels(layer.apply(to: input, time: 0, canvas: input))
        XCTAssertGreaterThan(output[7 * 4], 200)
        XCTAssertLessThan(output[8 * 4], 30)
    }

    func testDepthMaskKeepsPerspectiveWhenThereIsNoDepthMap() throws {
        let resources = try fixture([:], images: [
            "near.png": CIImage(color: .white).cropped(to: filterBox),
            "far.png": CIImage(color: .black).cropped(to: filterBox)
        ])
        let stripe = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 12, height: 64))
        let input = stripe.composited(over: CIImage(color: .black).cropped(to: filterBox))
        func render(_ mask: String, _ pointer: CGPoint = CGPoint(x: 0.5, y: 0.5)) throws -> [UInt8] {
            let pass: Object = ["textures": [NSNull(), NSNull(), mask],
                                "constantshadervalues": ["sens": 1, "scale": "1 1", "center": 1.5]]
            let spec: Object = ["file": "effects/depthparallax/effect.json", "passes": [pass]]
            let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: resources))
            return try pixels(layer.apply(to: input, time: 0, canvas: input, pointer: pointer))
        }
        let far = try render("far.png")
        // A missing depth map represents the far plane. The painted
        // mask controls the ray length but not the camera translation.
        let moved = CGPoint(x: 0.9, y: 0.5)
        XCTAssertGreaterThan(far[7 * 4], 220)
        XCTAssertLessThan(try render("far.png", moved)[7 * 4], 20)
        XCTAssertGreaterThan(try render("near.png", moved)[7 * 4], 220)
        XCTAssertLessThan(far[9 * 4], 20)
        XCTAssertGreaterThan(try render("near.png")[9 * 4], 220)
        XCTAssertLessThan(try render("near.png")[11 * 4], 60)
    }

    func testPerspectiveCropsToTopOriginDestinationQuad() throws {
        let settings: Object = ["point0": "0 0", "point1": "0.5 0", "point2": "0.5 0.5", "point3": "0 0.5"]
        let pass: Object = ["constantshadervalues": settings]
        let description: Object = ["file": "effects/perspective/effect.json", "passes": [pass]]
        let layer = try XCTUnwrap(LayerEffect(description, bindings: Bindings([:]), resources: fixture([:])))
        let image = try layer.apply(to: splitImage, time: 0, canvas: splitImage)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        func sample(_ x: CGFloat, _ y: CGFloat) -> [UInt8] {
            let region = CGRect(x: x, y: y, width: 1, height: 1)
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: region, format: .RGBA8, colorSpace: nil)
            return bytes
        }
        XCTAssertEqual(sample(8, 48)[3], 255)
        XCTAssertGreaterThan(sample(24, 48)[1], 150)
        XCTAssertEqual(sample(8, 16)[3], 0)
        XCTAssertEqual(sample(48, 48)[3], 0)
    }

    func testShineHighlightsHonorThresholdMaskTintAndTransparency() throws {
        let resources = try fixture([:], images: ["black.png": CIImage(color: .black).cropped(to: filterBox)])
        func render(_ threshold: Double, masked: Bool = false, input: CIImage? = nil) throws -> [UInt8] {
            let settings: Object = ["ui_editor_properties_ray_threshold": threshold, "color": "0 1 0",
                                    "raylength": 0, "noiseamount": 0]
            var pass: Object = ["constantshadervalues": settings]
            if masked { pass["textures"] = [NSNull(), "black.png"] }
            let desc: Object = ["file": "effects/shine/effect.json", "passes": [pass]]
            let effect = try XCTUnwrap(LayerEffect(desc, bindings: Bindings([:]), resources: resources))
            return try pixels(effect.apply(to: input ?? splitImage, time: 0, canvas: splitImage))
        }
        let off = try render(1)
        XCTAssertEqual(try render(0, masked: true), off)
        let on = try render(0.75)
        let left = (32 * 64 + 16) * 4, right = (32 * 64 + 48) * 4
        XCTAssertGreaterThan(Int(on[left+1]), Int(off[left+1]) + 100)
        XCTAssertLessThan(Int(on[left+1]), Int(off[left+1]) + 150)
        XCTAssertEqual(on[left], off[left])
        XCTAssertEqual(on[right+1], off[right+1])
        let empty = CIImage(color: .clear).cropped(to: filterBox)
        XCTAssertEqual(try render(0, input: empty), pixels(empty))
    }

    func testShineUsesStockNoiseUnlessThePassSuppliesItsOwn() throws {
        let black = CIImage(color: .black).cropped(to: filterBox)
        let white = CIImage(color: .white).cropped(to: filterBox)
        let fallback = try fixture([:], images: ["materials/util/noise.png": black])
        let stock = try fixture([:], images: [
            "materials/util/clouds_256.png": black,
            "materials/util/noise.png": white,
            "custom.png": white
        ])
        func render(_ resources: SceneResources, _ amount: Double, custom: Bool = false) throws -> [UInt8] {
            let values: Object = ["raythreshold": 0.75, "noiseamount": amount, "raylength": 0, "color": "0 1 0"]
            var pass: Object = ["constantshadervalues": values]
            if custom { pass["textures"] = [NSNull(), NSNull(), "custom.png"] }
            let spec: Object = ["file": "effects/shine/effect.json", "passes": [pass]]
            let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: resources))
            return try pixels(layer.apply(to: splitImage, time: 0, canvas: splitImage))
        }
        let unmodulated = try render(stock, 0)
        let blocked = try render(stock, 1)
        XCTAssertLessThan(blocked[1], unmodulated[1])
        XCTAssertEqual(try render(fallback, 1), blocked)
        XCTAssertEqual(try render(stock, 1, custom: true), unmodulated)
    }

    private func shineDot(_ resources: SceneResources, blur: Object, edges: Int? = nil,
                          length: Double = 0, kernel: Int? = nil) throws -> [UInt8] {
        let dot = CIImage(color: .white).cropped(to: CGRect(x: 30, y: 30, width: 4, height: 4))
            .composited(over: CIImage(color: .black).cropped(to: filterBox))
        let gate: Object = ["constantshadervalues": ["noiseamount": 0, "raythreshold": 0]]
        var cast: Object = ["constantshadervalues": ["rayintensity": 2, "raylength": length, "direction": 0]]
        if let edges { cast["combos"] = ["EDGES": edges] }
        var horizontal: Object = ["constantshadervalues": blur]
        if let kernel { horizontal["combos"] = ["KERNEL": kernel] }
        let vertical: Object = ["constantshadervalues": blur, "combos": ["VERTICAL": 1]]
        let passes: [Object] = [gate, cast, horizontal, vertical, [:]]
        let spec: Object = ["file": "effects/shine/effect.json", "passes": passes]
        let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: resources))
        return try pixels(layer.apply(to: dot, time: 0, canvas: dot))
    }

    func testShineReadsGaussianScaleAndPrefersExplicitBlurScale() throws {
        let resources = try fixture([:])
        let sharp = try shineDot(resources, blur: ["scale": "0 0"])
        let broad = try shineDot(resources, blur: ["scale": "2 2"])
        XCTAssertEqual(try shineDot(resources, blur: ["blurscale": "2 2"]), broad)
        XCTAssertEqual(try shineDot(resources, blur: ["blurscale": "0 0", "scale": "2 2"]), sharp)
        let shoulder = (32 * 64 + 37) * 4
        XCTAssertEqual(sharp[shoulder], 0)
        XCTAssertGreaterThan(broad[shoulder], 0)
    }

    func testStockShineBlurKernelControlsTheReachOfTheHalo() throws {
        let resources = try fixture([:])
        let setting: Object = ["scale": "1 1"]
        let near = try shineDot(resources, blur: setting, kernel: 2)
        let medium = try shineDot(resources, blur: setting, kernel: 1)
        let wide = try shineDot(resources, blur: setting, kernel: 0)
        let shoulder = (32 * 64 + 38) * 4
        let outer = (32 * 64 + 41) * 4
        XCTAssertEqual(near[shoulder], 0)
        XCTAssertGreaterThan(medium[shoulder], 0)
        XCTAssertEqual(medium[outer], 0)
        XCTAssertGreaterThan(wide[outer], 0)
    }

    func testShineFourEdgesCastAlongBothAxesAroundTheEmitter() throws {
        let resources = try fixture([:])
        let blur: Object = ["scale": "0 0"]
        let one = try shineDot(resources, blur: blur, edges: 1, length: 0.5)
        let four = try shineDot(resources, blur: blur, edges: 4, length: 0.5)
        XCTAssertEqual(try shineDot(resources, blur: blur, length: 0.5), four)
        // Probe a band away from the dot so different sample counts can
        // change the spacing between taps without changing the direction.
        func streaks(_ image: [UInt8]) -> Int {
            [(1, 0), (-1, 0), (0, 1), (0, -1)].filter { dx, dy in
                (6...14).contains { step in
                    let x = 32 + dx * step
                    let y = 32 + dy * step
                    return image[(y * 64 + x) * 4] > 0
                }
            }.count
        }
        XCTAssertEqual(streaks(one), 1)
        XCTAssertEqual(streaks(four), 4)
        XCTAssertEqual(four[(40 * 64 + 40) * 4], 0)
    }

    func testFilterRoutingPreservesLayerSourceAndRejectsForeignTargets() throws {
        let values: Object = ["Noise Intensity": 0.4, "Scan Line Intensity": 0.7,
                              "Scan Line Size": 2, "Scan Line Speed": 1, "Vignette Intensity": 0.3]
        let pass: Object = ["constantshadervalues": values, "textures": ["_rt_imagelayercomposite_12_a"]]
        let resources = try single("crt_scanline")
        let spec: Object = ["file": path, "passes": [pass]]
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: spec, resources: resources, layerID: 99))
        let desc = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: spec, resources: resources, layerID: 12))
        let layer = try XCTUnwrap(LayerEffect(desc, bindings: Bindings([:]), resources: resources))
        XCTAssertFalse(layer.isStatic)
        let a = try layer.apply(to: splitImage, time: 0, canvas: splitImage)
        let b = try layer.apply(to: splitImage, time: 1, canvas: splitImage)
        XCTAssertEqual(a.extent, filterBox)
        XCTAssertFalse(pixels(a) == pixels(b))
        XCTAssertFalse(pixels(a) == pixels(splitImage))
    }

    func testFilterDistortionsHonorGeometryAndBoundInputs() throws {
        let resources = try fixture([:])
        let tests: [(String, Object)] = [
            ("transform", ["offset": "0.2 0", "scale": "0.8 0.8", "angle": 0.5]),
            ("skew", ["top": 0.4, "bottom": 0, "right": 0, "left": 0]),
            ("irismovement", ["cursorscale": "2 1"]),
            ("swing", ["point0": "0 1", "point1": "1 1", "amount": 0.5]),
            ("shifthue", ["Speed": 0.25]),
            ("periodicshake", ["strength": 0.8, "duration": 4, "speed": 0.25]),
            ("cloudmotion", ["amount": 0.3, "direction": Double.pi / 2]),
            ("edgedetection", ["outlinecolor": "1 1 0", "outlinecolorbg": "0 0 1", "size": 1]),
            ("contrastbasedsharpness", ["Noise Alpha": 0.5]),
            ("nitro", ["speed": "0 1 0 -1", "colorstart": "0 1 0", "colorend": "0 0 1"]),
            ("channeloffset", ["redchanneloffset": 0.1, "greenchanneloffset": -0.3]),
            ("pyramidbloom", ["radius": 1, "strength": 1, "threshold": 0.1]),
            ("layeredblur", ["scale": "2 2", "compositeoffset": "4 4"])
        ]
        let original = pixels(splitImage)
        for (name, parameters) in tests {
            let raw: Object = ["file": "effects/\(name)/effect.json", "passes": [["constantshadervalues": parameters]]]
            let layer = try XCTUnwrap(LayerEffect(raw, bindings: Bindings([:]), resources: resources))
            let image = try layer.apply(to: splitImage, time: 1, canvas: splitImage, pointer: CGPoint(x: 1, y: 0.5))
            XCTAssertEqual(image.extent, filterBox, name)
            XCTAssertFalse(pixels(image) == original, name)
        }
        let invalid: Object = ["constantshadervalues": ["scale": "0 1"]]
        let broken = try WorkshopFilter(name: "transform", passes: [invalid], bindings: Bindings([:]), resources: resources)
        XCTAssertThrowsError(try broken.apply(to: splitImage, time: 0, pointer: .zero, spectrum: [], canvas: splitImage))
        XCTAssertThrowsError(try WorkshopFilter(name: "shifthue", passes: [["command": "copy"]],
                                                bindings: Bindings([:]), resources: resources))
    }

    func testCursorRippleProjectsThroughLayerAndRejectsOutsideHits() throws {
        let matrix = CGAffineTransform(translationX: 140, y: 60).scaledBy(x: -2, y: 1)
        func projected(_ x: Double, _ y: Double) -> CGPoint? {
            WorkshopRipple.project(CGPoint(x: x, y: y), output: CGSize(width: 200, height: 100), matrix: matrix,
                                   size: CGSize(width: 40, height: 40), pivot: CGPoint(x: 0.25, y: 0.5))
        }
        let hit = try XCTUnwrap(projected(0.6, 0.3))
        XCTAssertEqual(hit.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(hit.y, 0.75, accuracy: 0.0001)
        XCTAssertNil(projected(0.1, 0.3))
        XCTAssertNil(projected(0.6, 0.9))
    }

    // A narrow stroke must cross visible detail. A single vertical colour
    // boundary far from the cursor cannot reveal local refraction.
    private var rippleProbe: CIImage {
        var pixels = [UInt8]()
        for y in 0..<64 {
            for x in 0..<64 {
                pixels.append(contentsOf: [x % 2 == 0 ? 0 : 255, y % 2 == 0 ? 0 : 255, 64, 255])
            }
        }
        return CIImage(bitmapData: Data(pixels), bytesPerRow: 256, size: filterBox.size,
                       format: .RGBA8, colorSpace: nil)
    }

    func testCursorRippleClickSurvivesShortFrameAndDisconnectedPointer() throws {
        let input = rippleProbe
        let base = pixels(input)
        let effect = try WorkshopFilter(name: "cursorripple", passes: [[:], [:], [:]],
                                        bindings: Bindings([:]), resources: fixture([:]))
        func frame(_ time: Double, _ x: Double, active: Bool = true, pressed: Bool = false) throws -> [UInt8] {
            try pixels(effect.apply(to: input, time: time, pointer: CGPoint(x: x, y: 0.5),
                                    pointerActive: active, pointerDown: pressed, spectrum: [], canvas: input))
        }
        XCTAssertTrue(try frame(0, 0.25) == base)
        XCTAssertTrue(try frame(1.0 / 120, 0.25, pressed: true) == base)
        let click = try frame(1.0 / 60, 0.25)
        XCTAssertTrue(click != base)
        XCTAssertTrue(try frame(1.0 / 60, 0.25) == click)
        // Re-entry across the surface cannot draw a line from the last hit.
        _ = try frame(0, 0.2)
        _ = try frame(0.02, 0, active: false)
        XCTAssertTrue(try frame(0.04, 0.8) == base)
        // A large discontinuity discards the simulation and the stale
        // stroke origin. The next short movement can start a new wake.
        XCTAssertTrue(try frame(2, 0.2) == base)
        XCTAssertFalse(try frame(2.02, 0.35) == base)
    }

    func testCursorRippleUsesLayerDistancesForDiagonalStrokes() throws {
        let input = rippleProbe.cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))
        let passes: [Object] = [[:], ["constantshadervalues": ["ripplespeed": 0]],
                                ["constantshadervalues": ["ripplestrength": 0.04]]]
        let effect = try WorkshopFilter(name: "cursorripple", passes: passes,
                                        bindings: Bindings([:]), resources: fixture([:]))
        func frame(_ time: Double, _ x: Double, _ y: Double) throws -> [UInt8] {
            try pixels(effect.apply(to: input, time: time, pointer: CGPoint(x: x / 64, y: y / 32),
                                    spectrum: [], canvas: input))
        }
        let original = try frame(0, 22, 6)
        let wake = try frame(1.0 / 60, 42, 26)
        // A 45-degree stroke has equal normal components. The test
        // texture alternates red and green every pixel in X and Y.
        func peak(_ channel: Int) -> Int {
            stride(from: 32 * 4 + channel, to: wake.count, by: 64 * 4)
                .map { abs(Int(wake[$0]) - Int(original[$0])) }.max() ?? 0
        }
        let dx = peak(0), dy = peak(1)
        XCTAssertGreaterThan(dx, 3)
        XCTAssertEqual(dx, dy, accuracy: 2)
    }

    func testCursorRippleSweepsTheSegmentAndCombinesLinearStrength() throws {
        let input = rippleProbe
        let base = pixels(input)
        func render(_ strength: Double) throws -> [UInt8] {
            let passes: [Object] = [[:], ["constantshadervalues": ["ripplespeed": 0]],
                                    ["constantshadervalues": ["ripplestrength": strength]]]
            let filter = try WorkshopFilter(name: "cursorripple", passes: passes,
                                            bindings: Bindings([:]), resources: fixture([:]))
            _ = try filter.apply(to: input, time: 0, pointer: CGPoint(x: 0.25, y: 0.5), spectrum: [], canvas: input)
            return try pixels(filter.apply(to: input, time: 1.0 / 60, pointer: CGPoint(x: 0.75, y: 0.5),
                                           spectrum: [], canvas: input))
        }
        let weaker = try render(0.04)
        let stronger = try render(0.08)
        let center = 4 * (31 * 64 + 32) + 1
        let delta = abs(Int(weaker[center]) - Int(base[center]))
        XCTAssertGreaterThan(delta, 12)
        XCTAssertEqual(abs(Int(stronger[center]) - Int(base[center])), 2 * delta, accuracy: 2)
        let away = 4 * (20 * 64 + 32)
        XCTAssertEqual(stronger[away], base[away])
        XCTAssertEqual(stronger[away + 1], base[away + 1])
        XCTAssertTrue(try render(0) == base)
    }

    func testCursorRippleWakeIsStableAcrossRefreshRatesAndStopsAfterDecay() throws {
        let resources = try fixture([:])
        let passes: [Object] = [["constantshadervalues": ["ripplescale": 1]],
                                ["constantshadervalues": ["ripplespeed": 0.6, "rippledecay": 1]],
                                ["constantshadervalues": ["ripplestrength": 1]]]
        let base = pixels(rippleProbe)
        func stroke(_ rate: Int) throws -> [UInt8] {
            let effect = try WorkshopFilter(name: "cursorripple", passes: passes,
                                            bindings: Bindings([:]), resources: resources)
            func render(_ t: Double, _ x: Double) throws -> CIImage {
                try effect.apply(to: rippleProbe, time: t, pointer: CGPoint(x: x, y: 0.5),
                                 spectrum: [], canvas: rippleProbe)
            }
            for i in 0...(rate / 5) {
                let t = Double(i) / Double(rate)
                _ = try render(t, 0.15 + t)
            }
            let wake = pixels(try render(0.3, 0.35))
            XCTAssertFalse(wake == base)
            XCTAssertTrue(pixels(try render(0.3, 0.35)) == wake)
            XCTAssertTrue(pixels(try render(0.25, 0.35)) == base)
            _ = try render(0.30, 0.4)
            XCTAssertTrue(pixels(try render(4, 0.4)) == base)
            return wake
        }
        let reference = try stroke(60)
        XCTAssertTrue(try stroke(30) == reference)
        XCTAssertTrue(try stroke(120) == reference)
    }

    func testCursorRipplesRequireMotionAndResetOnSeek() throws {
        let passes: [Object] = [["constantshadervalues": ["ripplescale": 1]],
                                ["constantshadervalues": ["ripplespeed": 0.4, "rippledecay": 1]],
                                ["constantshadervalues": ["ripplestrength": 1]]]
        let spec: Object = ["file": "effects/cursorripple/effect.json", "passes": passes]
        let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: fixture([:])))
        func frame(_ time: Double, _ x: Double) throws -> [UInt8] {
            let image = try layer.apply(to: rippleProbe, time: time, canvas: rippleProbe, pointer: CGPoint(x: x, y: 0.5))
            return pixels(image)
        }
        let base = pixels(rippleProbe)
        XCTAssertTrue(try frame(0, 0.1) == base)
        XCTAssertFalse(try frame(0.1, 0.34) == base)
        XCTAssertTrue(try frame(0, 0.34) == base)
    }

    func testCursorRipplesUseImageCoordinatesAndBlockPaintedCollisions() throws {
        let bank = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 32, width: 64, height: 32))
        let mask = bank.composited(over: CIImage(color: .black).cropped(to: filterBox))
        let resources = try fixture([:], images: ["bank.png": mask])
        let passes: [Object] = [["constantshadervalues": ["ripplescale": 1]],
                                ["textures": [NSNull(), "bank.png"]],
                                ["constantshadervalues": ["ripplestrength": 1]]]
        let filter = try WorkshopFilter(name: "cursorripple", passes: passes, bindings: Bindings([:]), resources: resources)
        func frame(_ time: Double, _ x: CGFloat, _ y: CGFloat) throws -> [UInt8] {
            let image = try filter.apply(to: rippleProbe, time: time, pointer: CGPoint(x: x, y: y),
                                         spectrum: [], canvas: rippleProbe)
            return pixels(image)
        }
        let original = pixels(rippleProbe)
        _ = try frame(0, 0.1, 0.55)
        // A ring centered just above the water would otherwise leak into it.
        let dry = try frame(0.1, 0.34, 0.55)
        XCTAssertLessThanOrEqual(zip(dry, original).map { abs(Int($0) - Int($1)) }.max() ?? 0, 1)
        _ = try frame(0, 0.1, 0.517)
        let shoreline = try frame(1.0 / 60, 0.34, 0.517)
        XCTAssertTrue(shoreline == original)
        _ = try frame(0, 0.1, 0.25)
        XCTAssertFalse(try frame(0.1, 0.34, 0.25) == original)
        // Sub-threshold steps must still accumulate into a visible ripple.
        _ = try frame(0, 0.337, 0.25)
        XCTAssertTrue(try frame(0.01, 0.3385, 0.25) == original)
        XCTAssertFalse(try frame(0.02, 0.34, 0.25) == original)
    }

    func testResidentRefractionMatchesCanvasDisplacementAndMask() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let normal = CIImage(color: .red).cropped(to: CGRect(x: 32, y: 0, width: 32, height: 64))
            .composited(over: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 32, width: 20, height: 32)))
            .composited(over: CIImage(color: .black).cropped(to: filterBox))
        let mask = CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 50, height: 64))
            .composited(over: CIImage(color: .black).cropped(to: filterBox))
        let resources = try fixture([:], images: ["normal.png": normal, "mask.png": mask])
        let renderer = try resources.surfaceRenderer()
        let stream = renderer.stream
        let solid = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 32, width: 32, height: 32))
        let background = solid.composited(over: CIImage(color: .black).cropped(to: filterBox))
        let input = CIImage(color: .clear).cropped(to: filterBox)
        for amount in [-0.25, 0.25] {
            let pass: Object = ["textures": [NSNull(), "normal.png", "mask.png"],
                                "constantshadervalues": ["strength": amount]]
            let effect = try XCTUnwrap(LayerEffect(["file": "effects/refraction/effect.json", "passes": [Object(), pass]],
                                                   bindings: Bindings([:]), resources: resources))
            let reference = try effect.apply(to: input, time: 1, canvas: background)
            let result = try renderer.renderFrame {
                var u = [SIMD4<Float>](repeating: .zero, count: 12)
                u[0] = SIMD4(Float(SurfaceEffect.Kind.paint.rawValue), 0, 1, 0)
                u[2] = SIMD4(1, 1, 1, 1)
                u[4].y = 1
                let canvas = try renderer.apply([background, nil, nil, nil], uniforms: u)
                stream.registerCanvas(canvas, texture: try XCTUnwrap(renderer.texture(for: canvas)))
                let water = try renderer.apply([input, nil, nil, nil], uniforms: u)
                let result = try effect.apply(to: water, time: 1, canvas: canvas, renderer: renderer)
                XCTAssertNotNil(renderer.texture(for: result))
                return result
            }
            let expected = pixels(reference)
            XCTAssertTrue(expected.contains(255))
            XCTAssertTrue(expected.contains(0))
            let actual = pixels(result)
            let difference = zip(expected, actual).map { abs(Int($0) - Int($1)) }
            XCTAssertLessThanOrEqual(difference.max() ?? 255, 3)
        }
    }

    func testRefractionUsesCanvasAndNormalTexture() throws {
        let map = CIImage(color: CIColor(red: 0.95, green: 0.95, blue: 0.95)).cropped(to: filterBox)
        let resources = try fixture([:], images: ["map.png": map])
        let pass: Object = ["textures": [NSNull(), NSNull(), "map.png"], "constantshadervalues": ["strength": 0.2]]
        let layer = try XCTUnwrap(LayerEffect(["file": "effects/refraction/effect.json", "passes": [Object(), pass]],
                                              bindings: Bindings([:]), resources: resources))
        XCTAssertFalse(layer.independentOfCanvas)
        let result = try layer.apply(to: CIImage(color: .clear).cropped(to: filterBox), time: 0, canvas: splitImage)
        let colors = pixels(result)
        XCTAssertEqual(colors[3], 255)
        XCTAssertFalse(colors == pixels(splitImage))

        let painted = try fixture([:], images: ["normal.png": map, "mask.png": CIImage(color: .black).cropped(to: filterBox)])
        let stock: Object = ["textures": [NSNull(), "normal.png", "mask.png"]]
        let spec: Object = ["file": "effects/refraction/effect.json", "passes": [Object(), stock]]
        let water = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: painted))
        let sky = CIImage(color: .clear).cropped(to: filterBox)
        let untouched = try water.apply(to: sky, time: 0, canvas: splitImage)
        XCTAssertTrue(pixels(untouched).allSatisfy { $0 == 0 })
    }

    func testFrequencyGlowUsesHostSpectrumOnly() throws {
        let values: Object = ["Brightness": 1, "Color": "0 1 0", "Fixed Size": "1 1", "Max Freq Range": 1,
                              "Min Freq Range": 0, "Radius": 0.5, "Suppression": 1]
        let spec: Object = ["file": path, "passes": [["constantshadervalues": values]]]
        let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: single("test_shader")))
        XCTAssertTrue(layer.usesSpectrum)
        let black = CIImage(color: .black).cropped(to: filterBox)
        let quiet = try layer.apply(to: black, time: 1, canvas: black)
        XCTAssertTrue(pixels(quiet) == pixels(black))
        let loud = try layer.apply(to: black, time: 1, canvas: black, spectrum: [Float](repeating: 1, count: 128))
        XCTAssertGreaterThan(pixels(loud)[(32 * 64 + 32) * 4 + 1], 220)
        XCTAssertThrowsError(try layer.apply(to: black, time: 1, canvas: black, spectrum: [0]))
        XCTAssertThrowsError(try layer.apply(to: black, time: 1, canvas: black, spectrum: [Float](repeating: .nan, count: 128)))
    }

    func testFourLevelBloomChecksEveryIntermediateAndAxis() throws {
        let names = (0..<8).map { "buffer\($0)" }
        let writes = [0,1,0,2,3,2,4,5,4,6,7,6,4,2,0]
        var docs = [String: Object](), layout = [Object](), passes = [Object]()
        for i in 0..<16 {
            let isBlur = i < 12 && i % 3 != 0
            let vertical = i % 3 == 2
            let stage = i == 0 ? "lightmap" : i == 15 ? "apply" : i < 12 ? "downsample" : "upsample"
            let shader = isBlur ? "blur_gaussian" : stage
            let suffix = isBlur ? (vertical ? "_y" : "_x") : ""
            let material = "materials/" + prefix + shader + suffix + ".json"
            docs[material] = ["passes": [["shader": prefix + shader]]]
            var links: [Object] = [["index": 0, "name": i == 0 ? "source" : names[writes[i - 1]]]]
            if i == 15 { links.append(["index": 2, "name": "source"]) }
            var route: Object = ["material": material, "bind": links]
            if i < 15 { route["target"] = names[writes[i]] }
            layout.append(route)
            var values = Object()
            if i == 0 { values = ["gamma": 1, "opacity": 1, "radius": 1, "strength": 1, "threshold": 0.2] }
            if isBlur { values["radius"] = 1 }
            if i == 15 { values["Tint"] = "0 1 0" }
            var pass: Object = ["constantshadervalues": values]
            if isBlur && vertical { pass["combos"] = ["VERTICAL": 1] }
            passes.append(pass)
        }
        let targets = names.map { ["name": $0] }
        docs[path] = ["fbos": targets, "passes": layout]
        let resources = try fixture(docs)
        let effect: Object = ["file": path, "passes": passes]
        let layer = try XCTUnwrap(LayerEffect(effect, bindings: Bindings([:]), resources: resources))
        XCTAssertTrue(layer.isStatic)
        let image = try layer.apply(to: splitImage, time: 0, canvas: splitImage)
        let before = pixels(splitImage), after = pixels(image)
        let p = (32 * 64 + 33) * 4
        XCTAssertGreaterThan(after[p + 1], before[p + 1])
        XCTAssertEqual(after[p], before[p], accuracy: 1)
        layout[12]["target"] = "foreign"
        docs[path] = ["fbos": targets, "passes": layout]
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: effect, resources: fixture(docs)))
        passes[11]["combos"] = ["VERTICAL": 0]
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: ["passes": passes], resources: resources))
    }
}

extension WorkshopEffectTests {
    func testScreenValidatesShadowRouteAndAppliesBothStages() throws {
        let shadow = "materials/" + prefix + "shadow_map.json"
        let screen = "materials/" + prefix + "crt_screen.json"
        let first: Object = ["material": shadow, "bind": [["index": 0, "name": "in"]], "target": "shade"]
        var second: Object = ["material": screen, "bind": [["index": 0, "name": "shade"], ["index": 1, "name": "in"]]]
        func resources() throws -> SceneResources {
            try fixture([shadow: ["passes": [["shader": prefix + "shadow_map"]]],
                         screen: ["passes": [["shader": prefix + "crt_screen"]]],
                         path: ["fbos": [["name": "shade"]], "passes": [first, second]]])
        }
        let matte: Object = ["Static noise": 0.5, "Resolution": 0.5, "Vignette": 0.1]
        let display: Object = ["Scan line count": 0.5, "scan line strength": 0.4, "Brightness": 0.8, "Light bleed": 1,
                               "Saturation": 0.7, "Frequency": 0.5, "flicker strength": 0.5, "Border size": "0.5 0.5"]
        let passes = [["constantshadervalues": matte], ["constantshadervalues": display]]
        let raw: Object = ["file": path, "passes": passes]
        let layer = try XCTUnwrap(LayerEffect(raw, bindings: Bindings([:]), resources: resources()))
        XCTAssertFalse(layer.isStatic)
        let a = try layer.apply(to: splitImage, time: 0, canvas: splitImage)
        let b = try layer.apply(to: splitImage, time: 2, canvas: splitImage)
        XCTAssertEqual(a.extent, filterBox)
        XCTAssertFalse(pixels(a) == pixels(splitImage))
        XCTAssertFalse(pixels(a) == pixels(b))
        second["bind"] = [["index": 0, "name": "shade"], ["index": 1, "name": "unrelated"]]
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: raw, resources: resources()))
    }

    func testProjectedCloudsAreTransparentOutsideTheQuadAndVaryInside() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try SurfaceRenderer()
        let noise = WorkshopFilter.noiseImage()
        let base = CIImage(color: .black).cropped(to: filterBox)
        let points = [Vector(0,0.25,0,0), Vector(1,0.25,0,0), Vector(1,0.75,0,0), Vector(0,0.75,0,0)]
        var settings: [String: Vector] = ["animationspeed": .white, "fractals": Vector(repeating: 8),
                                         "thresholds": Vector(1,0,0,0), "depthfade": .white]
        for i in 0..<4 { settings["point\(i)"] = points[i] }
        func draw(_ time: Double) throws -> [UInt8] {
            let frame = WorkshopFrame(rect: filterBox, values: settings, time: time, pointer: .zero)
            return try pixels(renderer.projectedNoise(base, frame: frame, flags: ["WRITEALPHA": 1, "WORLEYMIX": 1],
                                                       noise: noise, reference: nil))
        }
        let still = try draw(0)
        let row = Int(filterBox.width) * 4
        XCTAssertEqual(still.prefix(row), pixels(base).prefix(row))
        XCTAssertEqual(still.suffix(row), pixels(base).suffix(row))
        XCTAssertGreaterThan(Set(stride(from: 0, to: still.count, by: 4).map { still[$0] }).count, 8)
        XCTAssertNotEqual(try draw(0.5), still)
        settings["opacity"] = .zero
        XCTAssertEqual(try draw(1), pixels(base))
        settings["point3"] = points[1]
        XCTAssertThrowsError(try draw(1))
    }

    func testProjectedCloudsThresholdAfterExponentAndUseSeparateCellCoverage() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try SurfaceRenderer()
        let base = CIImage(color: .black).cropped(to: filterBox)
        let values: [String: Vector] = [
            "point0": .zero, "point1": Vector(1,0,0,0), "point2": Vector(1,1,0,0), "point3": Vector(0,1,0,0),
            "colorlow": .white, "colorhigh": .white, "scale": .zero, "magnitude": .zero, "fractals": .white,
            "exponent": Vector(repeating: 2), "thresholds": Vector(1,0,0,0), "thresholdsoffset": Vector(repeating: 0.1)
        ]
        let frame = WorkshopFrame(rect: filterBox, values: values, time: 0, pointer: .zero)
        func coverage(_ type: Double, mix: Double = 0) throws -> Int {
            let flags = ["AB_TYPECOLOR": type, "WRITEALPHA": 1, "WORLEYMIX": mix]
            let result = try renderer.projectedNoise(base, frame: frame, flags: flags, noise: base, reference: nil)
            return Int(pixels(result)[0])
        }
        // At the origin four fixed cell centers are sqrt(0.5) away.
        // The nearest distance yields 0.6 after inversion and offset.
        // Their product gives coverage 0.5 before the same transfer.
        XCTAssertEqual(try coverage(3), 153, accuracy: 2)
        XCTAssertEqual(try coverage(3, mix: 1), 217, accuracy: 2)
        XCTAssertEqual(try coverage(2), 217, accuracy: 2)
    }

    func testNoiseRetainsOnlyKnownReferencesAndRejectsInvalidProjections() throws {
        var values: Object = ["Color low": "0 0 1", "Color high": "0 1 0", "Thresholds": "0 1", "Magnitude": 1,
                              "Opacity": 0.7, "Scale": "1 1", "animationspeed": 0.7, "Fractals": 99999,
                              "Fractal influence": 0.7, "Fractal scaling": 2, "point0": "0 0", "point1": "1 0",
                              "point2": "1 1", "point3": "0 1"]
        let material = "materials/" + prefix + "procedural_noise.json"
        let res = try fixture([path: ["passes": [["material": material]], "dependencies": [material]],
                               material: ["passes": [["shader": prefix + "procedural_noise"]]]],
                              images: ["mask.png": splitImage])
        func layer(_ target: String, mask: Any = NSNull()) throws -> LayerEffect {
            let pass: Object = ["combos": ["PERSPSWITCH": 1, "WRITEALPHA": 1], "constantshadervalues": values,
                                "textures": [NSNull(), mask, NSNull(), target]]
            guard let effect = try LayerEffect(["file": path, "passes": [pass]], bindings: Bindings([:]), resources: res)
            else { throw SceneDrawingError.invalid("missing noise effect") }
            return effect
        }
        let name = "_rt_imageLayerComposite_23_a"
        XCTAssertEqual(try layer(name, mask: "mask.png").referenceID, 23)
        XCTAssertThrowsError(try layer(name, mask: "missing.png"))
        XCTAssertThrowsError(try layer(name, mask: "_rt_invalid"))
        let effect = try layer(name)
        XCTAssertEqual(effect.referenceID, 23)
        XCTAssertFalse(effect.independentOfCanvas)
        XCTAssertThrowsError(try effect.apply(to: splitImage, time: 0, canvas: splitImage))
        func rendered(_ effect: LayerEffect, _ time: Double, _ background: CIColor) throws -> [UInt8] {
            let image = try effect.apply(to: splitImage, time: time, canvas: splitImage,
                                         previousLayers: [23: CIImage(color: background).cropped(to: filterBox)])
            XCTAssertEqual(image.extent, filterBox)
            return pixels(image)
        }
        let a = try rendered(effect, 0, .black)
        XCTAssertFalse(try rendered(effect, 1, .black) == a)
        XCTAssertFalse(try rendered(effect, 0, .white) == a)
        XCTAssertThrowsError(try layer("_rt_imageLayerComposite_23_a_b"))
        XCTAssertThrowsError(try layer("_rt_imageLayerComposite_-1_b"))
        values["Opacity"] = 0
        XCTAssertEqual(try rendered(layer(name), 0, .white), pixels(splitImage))
        values["Opacity"] = 0.7
        values["point3"] = "1 1"
        XCTAssertThrowsError(try rendered(layer(name), 0, .white))
    }

    func testWaveformsAreQuietWithoutHostAndValidateBothChannels() throws {
        let settings: Object = ["Audio exponent": 1, "Color": "0 0 1", "Wave smoothness": 0.2,
                                "Wave thickness": 1, "Opacity": 1, "Scope": 2, "Scale": 5, "Flow": 0.5]
        let line: Object = ["曲线颜色": "1 0 0", "曲线粗细": 0.01, "整体振幅": 0.5, "垂直位置": 0.1,
                            "频率范围 (0-63)": 63, "曲线透明度": 1, "区域颜色": "0 1 0"]
        for (kind, values) in [("audio_responsive_oscilloscope", settings), ("audio_line", line)] {
            let spec: Object = ["file": path, "passes": [["constantshadervalues": values]]]
            let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: single(kind)))
            XCTAssertTrue(layer.usesSpectrum)
            XCTAssertFalse(layer.isStatic)
            func frame(_ bins: [Float], _ time: Double = 0) throws -> [UInt8] {
                let image = try layer.apply(to: splitImage, time: time, canvas: splitImage, spectrum: bins)
                XCTAssertEqual(image.extent, filterBox)
                return pixels(image)
            }
            let original = pixels(splitImage)
            XCTAssertTrue(try frame([]) == original)
            XCTAssertTrue(try frame([Float](repeating: 0, count: 128)) == original)
            var signal = [Float](repeating: 0, count: 128)
            for index in 64..<124 { signal[index] = 1 }
            let active = try frame(signal)
            XCTAssertFalse(active == original)
            if kind.hasSuffix("oscilloscope") {
                XCTAssertFalse(try frame(signal, 2) == active)
                let clear = CIImage(color: .clear).cropped(to: filterBox)
                let masked = try layer.apply(to: clear, time: 0, canvas: clear, spectrum: signal)
                XCTAssertTrue(pixels(masked).allSatisfy { $0 == 0 })
            }
            XCTAssertThrowsError(try frame([1]))
            signal[0] = .infinity
            XCTAssertThrowsError(try frame(signal))
        }
    }

    func testFrameMasksFadeAndDisplayControlsModifyPixels() throws {
        let tests: [(String, Object)] = [
            ("framebuilder", ["size": "0.7 0.7", "notchsize": 0.5, "thickness": 0.08, "framecolor": "1 1 0",
                              "framealpha": "1 0", "insidealpha": "0 1", "outalpha": "0 0", "position": "0 0"]),
            ("roundedmask", ["size": "1 1", "radius": 1, "softness": 1]),
            ("cornersway", ["strength": 10, "cornerweights": "1 1 0 0", "directionweights": "1 0"]),
            ("distortionglitch", ["bouncex": 0.2, "fault1multiplier": 0.5, "cainterlacex": 0.01, "noiseopacity": 0.5]),
            ("lensdistorsion", ["center": "0.3 0.6", "chromaticaberration": 0.8, "distorsion1": 0.1, "zoom": 0.7]),
            ("tonemapping", ["exposureadjustment": 0.4, "whiteleveladjustment": 4]),
            ("fadeout", ["Age in Seconds": 2]),
            ("backgroundblend", ["blendoffset": "0 0", "blendscale": 1.2])
        ]
        let original = pixels(splitImage), res = try fixture([:])
        for (name, settings) in tests {
            let filter = try WorkshopFilter(name: name, passes: [["constantshadervalues": settings]],
                                            bindings: Bindings([:]), resources: res)
            let canvas = CIImage(color: .black).cropped(to: filterBox)
            let result = try filter.apply(to: splitImage, time: 1, pointer: .zero, spectrum: [], canvas: canvas)
            XCTAssertEqual(result.extent, filterBox)
            let bytes = pixels(result)
            XCTAssertFalse(bytes == original, name)
            if name == "roundedmask" || name == "framebuilder" {
                XCTAssertLessThan(bytes[3], 10)
                XCTAssertEqual(bytes[(32 * 64 + 32) * 4 + 3], 255)
            }
            if name == "fadeout" { XCTAssertEqual(bytes[3], 128, accuracy: 1) }
        }
    }
}

extension WorkshopEffectTests {
    func testBasicNoiseUsesVectorAmplitudeWithoutRequiringFractalControls() throws {
        let resources = try single("procedural_noise")
        var values: Object = ["Color high": "1 1 1", "Color low": "0 0 0", "Thresholds": "0 1", "Magnitude": "1 1",
                              "Opacity": 1, "Scale": "1 0.75", "animationspeed": 0, "Gradient": 1,
                              "Exponent": 1, "Offset": "0 0", "Seed": 0]
        func spec() -> Object { ["file": path, "passes": [["constantshadervalues": values]]] }
        let layer = try XCTUnwrap(LayerEffect(spec(), bindings: Bindings([:]), resources: resources))
        let output = try layer.apply(to: splitImage, time: 0, canvas: splitImage)
        let bytes = pixels(output)
        XCTAssertFalse(bytes == pixels(splitImage))
        XCTAssertGreaterThan(Set(stride(from: 0, to: bytes.count, by: 4).map { bytes[$0] }).count, 10)
        values["Fractal influence"] = 0.1
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: spec(), resources: resources))
    }

    func testRefractionRecognizesOnlyFixedBackgroundComposition() throws {
        let name = "materials/" + prefix + "refract.json"
        var backdrop: Object = ["material": "materials/util/effectcomposebackground.json", "compose": true]
        func resources() throws -> SceneResources {
            try fixture([name: ["passes": [["shader": prefix + "refract"]]],
                         path: ["passes": [backdrop, ["material": name]]]])
        }
        let pass: Object = ["constantshadervalues": ["strength": 0.1, "scale": "1 2"],
                            "textures": [NSNull(), "normal.png"]]
        let spec: Object = ["file": path, "passes": [Object(), pass]]
        let normalized = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: spec, resources: resources()))
        XCTAssertEqual(normalized["file"] as? String, "effects/refraction/effect.json")
        let stages = try normalized.objects("passes", limit: 2)
        let samplers = try XCTUnwrap(stages.last?["textures"] as? [Any])
        XCTAssertEqual(samplers.count, 3)
        XCTAssertTrue(samplers[1] is NSNull)
        XCTAssertEqual(samplers.last as? String, "normal.png")
        backdrop["command"] = "unexpected"
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: spec, resources: resources()))
        backdrop.removeValue(forKey: "command")
        let bad: Object = ["file": path, "passes": [["target": "foreign"], pass]]
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: bad, resources: resources()))
    }
}

extension WorkshopEffectTests {
    func testHistoryTransferAcceptsOnlyFixedPairAndNeverProducesACommand() throws {
        let begin = "materials/" + prefix + "motion_blur_accumulation.json"
        let end = "materials/" + prefix + "motion_blur_combine.json"
        let first: Object = ["material": begin, "target": "now", "bind": [
            ["index": 0, "name": "source"], ["index": 1, "name": "prior"]
        ]]
        let last: Object = ["material": end, "bind": [["index": 0, "name": "now"]]]
        var transfer: Object = ["command": "copy", "source": "now", "target": "prior"]
        func resources() throws -> SceneResources {
            let definition: Object = ["passes": [first, transfer, last], "fbos": [["name": "prior"], ["name": "now"]]]
            return try fixture([path: definition,
                                begin: ["passes": [["shader": prefix + "motion_blur_accumulation"]]],
                                end: ["passes": [["shader": prefix + "motion_blur_combine"]]]])
        }
        let firstPass: Object = ["constantshadervalues": ["rate": 0.25]]
        let raw: Object = ["file": path, "passes": [firstPass, Object()]]
        let normalized = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: raw, resources: resources()))
        XCTAssertEqual(normalized["file"] as? String, "effects/motionblur/effect.json")
        let passes = try normalized.objects("passes", limit: 2)
        XCTAssertEqual(passes.count, 2)
        XCTAssertTrue(passes.allSatisfy { $0["command"] == nil && $0["source"] == nil && $0["target"] == nil })
        transfer["target"] = "external"
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: raw, resources: resources()))
        transfer["target"] = "prior"
        transfer["command"] = "other"
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: raw, resources: resources()))
        transfer["command"] = "copy"
        transfer["script"] = "unrecognized"
        XCTAssertThrowsError(try WorkshopEffect.resolve(path: path, effect: raw, resources: resources()))
    }

    func testDotPatternMovesAndClippingUsesBackdropCoverage() throws {
        let dotted: Object = ["Alpha": 1, "Color": "1 0.6 0.3", "Default Circle Size": 0.1, "Map Influence": 0.2,
                              "Movement": "0 2", "Noise Movement": "2 1", "Rotate": 0.5, "Scale": 9, "Smoothing": 0.2]
        let raw: Object = ["file": path, "passes": [["constantshadervalues": dotted]]]
        let layer = try XCTUnwrap(LayerEffect(raw, bindings: Bindings([:]), resources: single("dot_matrix_mobile_fix")))
        let source = splitImage
        let a = try layer.apply(to: source, time: 0, canvas: source)
        let b = try layer.apply(to: source, time: 1, canvas: source)
        XCTAssertFalse(pixels(a) == pixels(source))
        XCTAssertFalse(pixels(a) == pixels(b))
        let mask: Object = ["file": path, "passes": [Object()]]
        let clip = try XCTUnwrap(LayerEffect(mask, bindings: Bindings([:]), resources: single("clipping_mask")))
        XCTAssertFalse(clip.independentOfCanvas)
        let backdrop = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
            .composited(over: CIImage(color: .clear).cropped(to: filterBox))
        let bytes = pixels(try clip.apply(to: source, time: 0, canvas: backdrop))
        XCTAssertEqual(bytes[3], 255)
        XCTAssertEqual(bytes[4 * 63 + 3], 0)
    }
}

extension WorkshopEffectTests {
    func testVersionedTintOnlyAcceptsNeutralPowerAndDefaultAlphaWriting() throws {
        let image = "workshop/987/color.png"
        let resources = try fixture([:], images: [image: CIImage(color: .white).cropped(to: filterBox)])
        func material(_ power: Any, alphaWriting: String = "default", version: Int = 2) throws -> Material? {
            let params: Object = ["color": "0.25 1 0.5", "Alpha": ["user": "level", "value": 1.0], "Power": power]
            let pass: Object = ["shader": "workshop/987/tint", "blending": "translucent",
                                "cullmode": "nocull", "depthtest": "disabled", "depthwrite": "disabled",
                                "alphawriting": alphaWriting, "combos": ["version": version], "textures": [image],
                                "constantshadervalues": params]
            return try FragmentImageMaterial.resolve("workshop/987/tint", passes: [pass], resources: resources,
                                                     bindings: Bindings(["level": "0.75"]))
        }
        let resolved = try XCTUnwrap(material(1))
        XCTAssertEqual(resolved.alpha, 0.75)
        XCTAssertEqual(resolved.tint.x, 0.25)
        XCTAssertEqual(resolved.tint.y, 1)
        XCTAssertTrue(resolved.programs.isEmpty)
        XCTAssertThrowsError(try material(2))
        XCTAssertThrowsError(try material(true))
        XCTAssertThrowsError(try material(["user": "exponent", "value": 1]))
        XCTAssertThrowsError(try material(1, alphaWriting: "forced"))
        XCTAssertThrowsError(try material(1, version: 3))
    }

    func testStockTintWavesRequireExactControlsAndRespectMaskDirectionAndTime() throws {
        let black = CIImage(color: .black).cropped(to: filterBox)
        let white = CIImage(color: .white).cropped(to: filterBox)
        let resources = try fixture([:], images: ["black.png": black, "white.png": white])
        let parameters: Object = ["brightness": ["user": "gain", "value": 1], "length": 1, "colormode": 0, "speedx": 0.25]
        func descriptor(_ mode: Int, _ texture: String) -> Object {
            let pass: Object = ["combos": ["HUEMODE": mode], "constantshadervalues": parameters,
                                "textures": [NSNull(), texture]]
            return ["file": "effects/tint/effect.json", "passes": [pass]]
        }
        func effect(_ mode: Int, _ texture: String, gain: Double = 1) throws -> LayerEffect? {
            try LayerEffect(descriptor(mode, texture), bindings: Bindings(["gain": String(gain)]), resources: resources)
        }
        func frame(_ layer: LayerEffect, time: Double = 0) throws -> [UInt8] {
            pixels(try layer.apply(to: white, time: time, canvas: black))
        }
        let x = try XCTUnwrap(effect(0, "white.png")), y = try XCTUnwrap(effect(1, "white.png"))
        XCTAssertFalse(x.isStatic)
        let base = try frame(x)
        XCTAssertFalse(try frame(y) == base)
        XCTAssertFalse(try frame(x, time: 1) == base)
        XCTAssertTrue(try frame(XCTUnwrap(effect(0, "black.png"))) == pixels(white))
        XCTAssertTrue(try frame(XCTUnwrap(effect(1, "white.png", gain: 0))) == pixels(black))
        XCTAssertThrowsError(try effect(2, "white.png"))
        XCTAssertThrowsError(try effect(1, "_rt_fullframebuffer"))
        let unknown: Object = ["file": "effects/tint/effect.json", "passes": [["constantshadervalues": parameters]]]
        XCTAssertNil(try WorkshopEffect.resolve(path: "effects/tint/effect.json", effect: unknown, resources: resources))
    }
}

extension WorkshopEffectTests {
    func testScrollingTintUsesFixedLocalControlsWithoutAnInclude() throws {
        let shader = "workshop/321/custom_tint", file = "workshop/321/chips.png"
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
        let source = white.composited(over: CIImage(color: .black).cropped(to: filterBox))
        let resources = try fixture([:], images: [file: source])
        let values: Object = ["Bright": 1, "Power": 1, "Scroll 1 X": 0.5, "Scroll 1 Y": 0,
                              "color": ["user": "accent", "value": "0 0 1"]]
        var pass: Object = ["blending": "translucent", "shader": shader, "textures": [file],
                            "constantshadervalues": values]
        func load() throws -> Material? {
            try FragmentImageMaterial.resolve(shader, passes: [pass], resources: resources,
                                              bindings: Bindings(["accent": "1 0 0"]))
        }
        func sample(_ material: Material, time: Double) throws -> [UInt8] {
            let program = try XCTUnwrap(material.programs.first)
            XCTAssertFalse(program.isStatic)
            let input = material.texture.frame(at: time)
            let out = try program.apply(to: input, time: time, canvas: input)
            let offset = (32 * 64 + 12) * 4
            return Array(pixels(out)[offset..<offset + 4])
        }
        let material = try XCTUnwrap(load())
        XCTAssertEqual(try sample(material, time: 0), [255, 0, 0, 255])
        XCTAssertEqual(try sample(material, time: 1), [0, 0, 0, 255])
        pass["combos"] = Object()
        pass["constantshadervalues"] = values.merging(["Alpha": 0.5]) { _, new in new }
        let half = try XCTUnwrap(load())
        XCTAssertEqual(try sample(half, time: 0)[3], 128, accuracy: 1)
        pass["combos"] = ["arbitrary": 1]
        XCTAssertThrowsError(try load())
        pass.removeValue(forKey: "combos")
        for key in ["Power", "Extra"] {
            pass["constantshadervalues"] = values.merging([key: 2]) { _, new in new }
            XCTAssertThrowsError(try load())
        }
        pass["constantshadervalues"] = values
        pass["textures"] = ["workshop/321/../321/chips.png"]
        XCTAssertThrowsError(try load())
        pass["textures"] = [file, file]
        XCTAssertThrowsError(try load())
        pass["textures"] = [file]
        pass["shader"] = "workshop/321/unrelated"
        XCTAssertThrowsError(try load())
    }

    func testExplicitLensAspectAndSpinFalloffAreRetained() throws {
        let resources = try single("lens_distorsion")
        let parameters: Object = ["Chromatic aberration": 0, "Distorsion 1": 0.7, "Distorsion 2": 0.1,
                                  "Focus length": 1, "General": 1, "Zoom": 1, "center": "0.25 0.5", "size": 1]
        func rendered(_ ratio: Double) throws -> [UInt8] {
            let values = parameters.merging(["ratio": ratio]) { _, new in new }
            let spec: Object = ["file": path, "passes": [["constantshadervalues": values]]]
            let lens = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: resources))
            return pixels(try lens.apply(to: splitImage, time: 0, canvas: splitImage))
        }
        XCTAssertFalse(try rendered(1) == rendered(0.35))
        let spin: Object = ["angle": 0, "center": "0.5 0.5", "size": 0.2, "ratio": 1, "feather": 0.1, "speed": 0.25]
        let raw: Object = ["file": path, "passes": [["constantshadervalues": spin]]]
        let desc = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: raw, resources: single("spin")))
        let loaded = try desc.objects("passes", limit: 1)
        let retained = try XCTUnwrap(loaded.first?["constantshadervalues"] as? Object)
        XCTAssertEqual(Set(retained.keys), Set(spin.keys))
    }
}

extension WorkshopEffectTests {
    func testMaskedLensRequiresKnownVariantAndDepthMapUsesPointer() throws {
        let values: Object = ["Chromatic aberration": 0.25, "Distorsion 1": 0.2, "Distorsion 2": 0,
                              "Focus length": 1, "General": 0.5, "Zoom": 1, "Center": "0.3 0.5"]
        var pass: Object = ["constantshadervalues": values, "textures": [NSNull(), "white.png"],
                            "combos": ["TYPE": 1, "INVERT": 0]]
        let lens = try single("lens_distorsion")
        func normalized() throws -> Object? {
            try WorkshopEffect.resolve(path: path, effect: ["file": path, "passes": [pass]], resources: lens)
        }
        let resources = try fixture([:], images: ["white.png": CIImage(color: .white).cropped(to: filterBox)])
        let spec = try XCTUnwrap(normalized())
        let effect = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: resources))
        let result = try effect.apply(to: splitImage, time: 0, canvas: splitImage)
        XCTAssertFalse(pixels(result) == pixels(splitImage))
        pass["combos"] = ["TYPE": 1, "INVERT": 1]
        XCTAssertNotNil(try normalized())
        pass["combos"] = ["TYPE": 1, "INVERT": 2]
        XCTAssertNil(try normalized())
        pass["combos"] = ["TYPE": 2, "INVERT": 0]
        XCTAssertNil(try normalized())
        pass["combos"] = ["TYPE": 1]
        pass["textures"] = nil
        XCTAssertNotNil(try normalized())
        pass["combos"] = ["TYPE": 0]
        XCTAssertNotNil(try normalized())
        pass["textures"] = ["other.png"]
        XCTAssertNil(try normalized())
        let depth: Object = ["1. strength/ distance": 1, "2. midlevel": 0, "3. normalize to center": 1,
                             "4. invert depth map": 0]
        let field: Object = ["constantshadervalues": depth, "textures": [NSNull(), "white.png"]]
        let raw: Object = ["file": path, "passes": [field]]
        let desc = try XCTUnwrap(WorkshopEffect.resolve(path: path, effect: raw, resources: single("depth_map")))
        let parallax = try XCTUnwrap(LayerEffect(desc, bindings: Bindings([:]), resources: resources))
        let left = try parallax.apply(to: splitImage, time: 0, canvas: splitImage, pointer: .zero)
        let right = try parallax.apply(to: splitImage, time: 0, canvas: splitImage, pointer: CGPoint(x: 1, y: 1))
        XCTAssertFalse(pixels(left) == pixels(right))
    }

    func testRibbonCurvesAreBoundedAndSineInputStaysLocal() throws {
        let values: Object = ["Number of ribbons": 1_000_000, "Twist period": 1, "Wave period": 1.25]
        let raw: Object = ["file": path, "passes": [["constantshadervalues": values]]]
        let effect = try XCTUnwrap(LayerEffect(raw, bindings: Bindings([:]), resources: single("wave_gfx")))
        let a = try effect.apply(to: splitImage, time: 0, canvas: splitImage)
        let b = try effect.apply(to: splitImage, time: 0.8, canvas: splitImage)
        XCTAssertEqual(a.extent, filterBox)
        XCTAssertFalse(pixels(a) == pixels(b))
        let sine: Object = ["Amplitude": 1, "Frequency": 0.2, "Intensity": 0.2, "Offset": "0 0", "Speed": 0.5,
                            "Thickness": 2, "Wave Color": "0 1 0", "Wave Opacity": 1]
        let pass: Object = ["constantshadervalues": sine, "textures": ["_rt_imageLayerComposite_40_a"],
                            "combos": ["AUDIOPROCESSING": 3]]
        let wave: Object = ["file": path, "passes": [pass]]
        let res = try single("sine_wave")
        XCTAssertNil(try WorkshopEffect.resolve(path: path, effect: wave, resources: res, layerID: 20))
        let layer = try XCTUnwrap(LayerEffect(wave, bindings: Bindings([:]), resources: res, layerID: 40))
        XCTAssertTrue(layer.usesSpectrum)
        let baseline = try layer.apply(to: splitImage, time: 0, canvas: splitImage)
        let responsive = try layer.apply(to: splitImage, time: 0, canvas: splitImage,
                                         spectrum: [Float](repeating: 0.5, count: 128))
        XCTAssertFalse(pixels(responsive) == pixels(baseline))
    }

    func testPixelScaleAndRadialBlurPreserveSourceExtent() throws {
        let pixelsSpec: Object = ["file": path, "passes": [["constantshadervalues": ["resolution_scale": 0.11]]]]
        let pixelate = try XCTUnwrap(LayerEffect(pixelsSpec, bindings: Bindings([:]), resources: single("pixelate")))
        // Move the edge off the grid origin so a pixel spans both sides.
        let edge = splitImage.clampedToExtent().transformed(by: .init(translationX: 3, y: 0)).cropped(to: filterBox)
        let result = try pixelate.apply(to: edge, time: 0, canvas: edge)
        XCTAssertEqual(result.extent, filterBox)
        XCTAssertFalse(pixels(result) == pixels(edge))
        let settings: Object = ["center": "0.3 0.5", "scale": 8]
        let radial: Object = ["file": "effects/blurradial/effect.json", "passes": [["constantshadervalues": settings]]]
        let layer = try XCTUnwrap(LayerEffect(radial, bindings: Bindings([:]), resources: fixture([:])))
        let output = try layer.apply(to: splitImage, time: 0, canvas: splitImage)
        XCTAssertEqual(output.extent, filterBox)
        XCTAssertFalse(pixels(output) == pixels(splitImage))
    }
}

extension WorkshopEffectTests {
    func testHighlightBloomSeparatesSourceAndOutputMasksAndRespectsControls() throws {
        let names = ["lightmap", "blur_gaussian_x", "blur_gaussian_y", "apply"]
        var layout = [Object](), docs = [String: Object]()
        for (i, name) in names.enumerated() {
            let material = "materials/" + prefix + name + ".json"
            docs[material] = ["passes": [["shader": prefix + ((i == 1 || i == 2) ? "blur_gaussian" : name)]]]
            var links: [Object] = [["index": 0, "name": ["in", "a", "b", "a"][i]]]
            if i == 3 { links.append(["index": 2, "name": "in"]) }
            var route: Object = ["material": material, "bind": links]
            if i < 3 { route["target"] = i == 1 ? "b" : "a" }
            layout.append(route)
        }
        docs[path] = ["passes": layout, "fbos": [["name": "a"], ["name": "b"]]]
        let dark = CIImage(color: .black).cropped(to: filterBox)
        let light = CIImage(color: .white).cropped(to: filterBox)
        let left = light.cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64)).composited(over: dark)
        let right = light.cropped(to: CGRect(x: 32, y: 0, width: 32, height: 64)).composited(over: dark)
        let res = try fixture(docs, images: ["left.png": left, "right.png": right, "black.png": dark])
        func result(threshold: Double = 0.2, opacity: Double = 1, source: String = "left.png") throws -> [UInt8] {
            let lightmap: Object = ["Threshold": threshold, "Gamma": 1, "Damp brightness": 1]
            let apply: Object = ["strength": 1, "Opacity": opacity, "Tint": "0 1 0"]
            let passes: [Object] = [
                ["constantshadervalues": lightmap, "textures": [NSNull(), source]],
                ["constantshadervalues": ["radius": 3]],
                ["combos": ["VERTICAL": 1], "constantshadervalues": ["radius": 3]],
                ["constantshadervalues": apply, "textures": [NSNull(), "right.png"]]
            ]
            let effect = try XCTUnwrap(LayerEffect(["file": path, "passes": passes],
                                                   bindings: Bindings([:]), resources: res))
            return pixels(try effect.apply(to: left, time: 0, canvas: dark))
        }
        let before = pixels(left)
        XCTAssertTrue(try result(opacity: 0) == before)
        XCTAssertTrue(try result(threshold: 1.1) == before)
        XCTAssertTrue(try result(source: "black.png") == before)
        let halo = try result()
        let p = (32 * 64 + 33) * 4
        XCTAssertGreaterThan(halo[p + 1], 0)
        XCTAssertEqual(halo[p], 0)
        XCTAssertEqual(halo[p + 2], 0)
        XCTAssertEqual(halo[p + 4 * 24 + 1], 0)
    }
}

extension WorkshopEffectTests {
    func testWaterCausticsReadTheCellAndDiffuseMapsIndependently() throws {
        let black = CIImage(color: .black).cropped(to: filterBox)
        let white = CIImage(color: .white).cropped(to: filterBox)
        let resources = try fixture([:], images: ["on.png": white, "off.png": black])
        let source = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25)).cropped(to: filterBox)
        func sample(_ blur: Double, mask: String = "on.png", blend: Int = 31) throws -> [UInt8] {
            let values: Object = ["blur": blur, "colorstart": "1 1 1", "colorend": "1 1 1",
                                  "glow": 0, "brightness": 1, "distortion": 0]
            let pass: Object = ["constantshadervalues": values, "combos": ["BLENDMODE": blend],
                                "textures": [NSNull(), mask, "on.png", "off.png", "off.png", "off.png"]]
            let effect = try SurfaceEffect(kind: .watercaustics, passes: [pass],
                                           bindings: Bindings([:]), resources: resources)
            let image = try effect.apply(to: source, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
            return Array(pixels(image).prefix(4))
        }
        XCTAssertEqual(try sample(0), [255, 255, 255, 255])
        XCTAssertEqual(try sample(1), [64, 64, 64, 255])
        XCTAssertEqual(try sample(0, mask: "off.png"), [64, 64, 64, 255])
        XCTAssertEqual(try sample(0, blend: 32), [128, 128, 128, 255])
    }
}
