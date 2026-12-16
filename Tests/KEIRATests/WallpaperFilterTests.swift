import CoreImage
import XCTest
@testable import KEIRA

final class WallpaperFilterTests: XCTestCase {
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private let context = CIContext()

    func testClassicToneCurvesAndColorSeparation() throws {
        let ramp: [UInt8] = [64, 128, 192].flatMap { [$0, $0, $0, 255] }
        let daylight = try render(.middaySun, input: ramp, width: 3)
        let studio = try render(.studioLighting, input: ramp, width: 3)
        let moon = try render(.moonLight, input: ramp, width: 3)
        // Gold shadows and nearly white highlights, cool lifted studio shadows,
        // and the distinct blue cast of moonlit midtones.
        XCTAssertGreaterThan(Int(daylight[0]) - Int(daylight[2]), 90)
        XCTAssertGreaterThan(daylight[10], 225)
        XCTAssertGreaterThan(studio[2], 95)
        XCTAssertGreaterThan(studio[2], studio[0])
        XCTAssertGreaterThan(Int(moon[6]) - Int(moon[4]), 20)

        for filter in WallpaperImageFilter.wallpaperEngineFilters where filter != .retroHandheld {
            let grade = try XCTUnwrap(filter.classicGrade)
            for curve in [grade.neutral, grade.channel, grade.vivid] {
                XCTAssertEqual(curve.count, 9, filter.title)
            }
            for hue in [grade.red, grade.green, grade.blue, grade.cyan, grade.magenta, grade.yellow] {
                XCTAssertEqual(hue.tone.count, 5, filter.title)
            }
        }
    }

    func testRetroHandheldQuantizesChannelsBeforeApplyingTheOliveRamp() throws {
        let result = try render(.retroHandheld, input: [
            0, 0, 0, 255, 70, 70, 70, 255, 0, 120, 0, 255, 128, 128, 128, 255, 230, 230, 230, 255
        ], width: 5)
        XCTAssertEqual(Array(result[0..<4]), Array(result[4..<8]))
        XCTAssertGreaterThan(Int(result[8]) - Int(result[4]), 40)
        XCTAssertGreaterThan(result[13], result[12])
        XCTAssertGreaterThan(result[12], result[14])
        XCTAssertGreaterThan(result[17], 195)
    }

    func testGalleryNavigationAndCancelPreserveOtherAdjustments() {
        let choices = [WallpaperImageFilter.none] + WallpaperImageFilter.wallpaperEngineFilters
        func move(_ item: WallpaperImageFilter, _ direction: LibraryGridNavigationDirection) -> WallpaperImageFilter? {
            WallpaperFilterSelection.destination(from: item, direction: direction, in: choices)
        }
        XCTAssertEqual(move(.vibrantContrast, .down), .shadowBoost)
        XCTAssertEqual(move(.shadowBoost, .up), .vibrantContrast)
        XCTAssertEqual(move(.hybridThermal, .right), .vibrantContrast)
        XCTAssertEqual(move(.studioLighting, .down), .retroHandheld)
        XCTAssertNil(move(.retroHandheld, .right))
        XCTAssertNil(move(.none, .up))

        var value = WallpaperPresentation(imageFilter: .honey, imageFilterStrength: 0.42)
        let initial = WallpaperFilterSelection(value)
        value = initial.applying(.none, to: value)
        value = initial.applying(.amber, to: value)
        XCTAssertEqual(value.imageFilterStrength, 0.42)
        value.brightness = 0.2
        let restored = initial.restoring(in: value)
        XCTAssertEqual(restored.imageFilter, .honey)
        XCTAssertEqual(restored.imageFilterStrength, 0.42)
        XCTAssertEqual(restored.brightness, 0.2)
        value.imageFilterStrength = 0
        XCTAssertEqual(WallpaperFilterSelection(value).applying(.sunrise, to: value).imageFilterStrength, 1)
    }

    func testAllPresetsRenderDistinctPixelsAndRoundTrip() throws {
        XCTAssertEqual(WallpaperImageFilter.wallpaperEngineFilters.count, 25)
        XCTAssertEqual(WallpaperImageFilter.keiraEffects.count, 8)
        XCTAssertEqual(WallpaperImageFilter.beach.rawValue, "lutx32_beach")
        XCTAssertEqual(WallpaperImageFilter.beach.title, "Beach")
        var outputs = Set<Data>()
        var input: [UInt8] = []
        let steps: [UInt8] = [0, 85, 170, 255]
        for b in steps {
            for g in steps {
                for r in steps {
                    input += [r, g, b, 255]
                }
            }
        }
        for filter in WallpaperImageFilter.allCases {
            let saved = try JSONEncoder().encode(filter)
            XCTAssertEqual(try JSONDecoder().decode(WallpaperImageFilter.self, from: saved), filter)
            let pixels = try render(filter, input: input, width: 8)
            XCTAssertTrue(outputs.insert(Data(pixels)).inserted, filter.title)
        }
    }

    func testStrengthInterpolatesInDisplaySpaceAndLeavesManualControlsAlone() throws {
        let input: [UInt8] = [88, 147, 204, 255, 171, 71, 105, 255]
        let full = try render(.moonLight, input: input, width: 2)
        let half = try render(.moonLight, input: input, width: 2, strength: 0.5)
        for i in input.indices {
            XCTAssertEqual(Double(half[i]), (Double(input[i]) + Double(full[i])) / 2, accuracy: 2)
        }
        let muted = WallpaperPresentation(imageFilter: .hybridThermal, imageFilterStrength: 0,
                                          contrast: 1.1, hueShift: 20)
        XCTAssertEqual(muted.makeCoreImageFilters().map(\.name), ["CIColorControls", "CIHueAdjust"])
        XCTAssertTrue(WallpaperPresentation.default.makeCoreImageFilters().isEmpty)
        XCTAssertTrue(WallpaperFilterPipeline.filters(
            forPreset: "unknown", strength: 1, brightness: 0, contrast: 1, saturation: 1, hueShift: 0
        ).isEmpty)
    }

    func testThermalUsesFalseColorAndNeonTraceRespondsToNeighbors() throws {
        let ramp = (0..<32).flatMap { i -> [UInt8] in
            let level = UInt8(i * 8)
            return [level, level, level, 255]
        }
        let image = Array(repeating: ramp, count: 32).flatMap { $0 }
        let thermal = try render(.hybridThermal, input: image, width: 32)
        let cool = (16 * 32 + 7) * 4
        let hot = (16 * 32 + 21) * 4
        XCTAssertGreaterThan(thermal[cool + 2], thermal[cool])
        XCTAssertGreaterThan(thermal[hot], thermal[hot + 2])
        var uniform = Array(repeating: UInt8(0), count: 32 * 32 * 4)
        for i in stride(from: 3, to: uniform.count, by: 4) { uniform[i] = 255 }
        var edge = uniform
        for row in 0..<32 {
            let offset = (row * 32 + 16) * 4
            edge.replaceSubrange(offset..<(offset + 64), with: repeatElement(255, count: 64))
        }
        let flat = try render(.neonTrace, input: uniform, width: 32)
        let traced = try render(.neonTrace, input: edge, width: 32)
        let near = (16 * 32 + 15) * 4
        XCTAssertEqual(uniform[near], edge[near])
        XCTAssertGreaterThan(Int(traced[near]) - Int(flat[near]), 50)
    }

    private func render(_ filter: WallpaperImageFilter, input: [UInt8], width: Int,
                        strength: Double = 1) throws -> [UInt8] {
        let size = CGSize(width: width, height: input.count / (width * 4))
        var image = CIImage(bitmapData: Data(input), bytesPerRow: width * 4, size: size,
                            format: .RGBA8, colorSpace: space)
        for operation in WallpaperFilterPipeline.presetFilters(filter, strength: strength) {
            operation.setValue(image, forKey: kCIInputImageKey)
            image = try XCTUnwrap(operation.outputImage, filter.title)
        }
        var output = [UInt8](repeating: 0, count: input.count)
        context.render(image, toBitmap: &output, rowBytes: width * 4,
                       bounds: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: space)
        return output
    }
}
