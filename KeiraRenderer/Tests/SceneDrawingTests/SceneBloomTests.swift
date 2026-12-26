// SPDX-License-Identifier: MIT

import CoreImage
import XCTest
@testable import SceneDrawing

final class SceneBloomTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let frame = CGRect(x: 0, y: 0, width: 1280, height: 720)

    private func sample(_ image: CIImage, x: Int = 640) -> [Int] {
        var rgba = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: x, y: 360, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return rgba.map(Int.init)
    }

    func testHDRSceneSelectsAuthoredBloomControlsUnlessOverridden() throws {
        var spec: Object = ["hdr": true, "bloom": true, "bloomhdrstrength": 0, "bloomstrength": 2]
        let bloom = try SceneBloom(spec, bindings: Bindings([:]))
        XCTAssertTrue(bloom.hdr)
        XCTAssertEqual(bloom.intensity.at(0).x, 0)
        let white = CIImage(color: .white).cropped(to: frame)
        XCTAssertEqual(sample(bloom.apply(white, time: 0))[0], 170, accuracy: 2)
        spec["bloomhdr"] = false
        XCTAssertEqual(try SceneBloom(spec, bindings: Bindings([:])).intensity.at(0).x, 2)
    }

    func testDualProfileOnSDRKeepsHighlightsAndRespectsExplicitHDR() throws {
        var spec: Object = ["hdr": true, "bloom": true, "bloomhdrstrength": 2,
                            "bloomstrength": 1.8, "bloomthreshold": 0.9]
        let sdr = try SceneBloom(spec, bindings: Bindings([:]))
        XCTAssertFalse(sdr.hdr)
        XCTAssertEqual(sdr.intensity.at(0).x, 1.8)
        XCTAssertEqual(sdr.threshold.at(0).x, 0.9)
        spec["bloomhdr"] = true
        XCTAssertTrue(try SceneBloom(spec, bindings: Bindings([:])).hdr)
        spec["bloomhdr"] = nil
        spec["bloomhdrstrength"] = 0
        XCTAssertFalse(try SceneBloom(spec, bindings: Bindings([:])).hdr)
    }

    func testZeroHDRStrengthKeepsTheStandardProfileOnSDR() throws {
        var spec: Object = ["hdr": true, "bloom": true, "bloomhdrstrength": 0,
                            "bloomstrength": 2, "bloomthreshold": 0.9]
        let ramp = CIImage(color: CIColor(red: 0.75, green: 0.75, blue: 0.75)).cropped(to: frame)
        let dim = try SceneBloom(spec, bindings: Bindings([:]))
        XCTAssertFalse(dim.hdr)
        XCTAssertEqual(sample(dim.apply(ramp, time: 0)), [191, 191, 191, 255])
        spec["bloomthreshold"] = 0.65
        let bright = try SceneBloom(spec, bindings: Bindings([:]))
        XCTAssertEqual(sample(bright.apply(ramp, time: 0))[0], 229, accuracy: 2)
        spec["bloomhdr"] = true
        XCTAssertTrue(try SceneBloom(spec, bindings: Bindings([:])).hdr)
    }

    func testStandardBloomCutoffStrengthAndChroma() throws {
        let bloom = try SceneBloom(["bloom": true], bindings: Bindings([:]))
        let explicit = try SceneBloom(["bloom": true, "bloomthreshold": 0.65, "bloomstrength": 2], bindings: Bindings([:]))
        let off = try SceneBloom([:], bindings: Bindings([:]))
        let gray = CIImage(color: CIColor(red: 184 / 255.0, green: 184 / 255.0, blue: 184 / 255.0)).cropped(to: frame)
        XCTAssertEqual(sample(off.apply(gray, time: 0)), [184, 184, 184, 255])
        let bright = sample(bloom.apply(gray, time: 0))
        XCTAssertEqual(bright, sample(explicit.apply(gray, time: 0)))
        XCTAssertEqual(bright[0], 210, accuracy: 2)
        let dim = CIImage(color: CIColor(red: 152 / 255.0, green: 152 / 255.0, blue: 152 / 255.0)).cropped(to: frame)
        XCTAssertEqual(sample(bloom.apply(dim, time: 0)), [152, 152, 152, 255])
        let tint = CIColor(red: 136 / 255.0, green: 168 / 255.0, blue: 191 / 255.0)
        let color = CIImage(color: tint).cropped(to: frame)
        let display = sample(bloom.apply(color, time: 0))
        let linear = color.applyingFilter("CISRGBToneCurveToLinear")
        let mapped = sample(bloom.apply(linear, time: 0, linearSource: true).applyingFilter("CILinearToSRGBToneCurve"))
        for (channel, expected) in [158, 202, 235, 255].enumerated() {
            XCTAssertEqual(display[channel], expected, accuracy: 3)
            XCTAssertEqual(mapped[channel], display[channel], accuracy: 2)
        }
    }

    func testStandardBloomSpreadsAcrossEdge() throws {
        let bloom = try SceneBloom(["bloom": true], bindings: Bindings([:]))
        let white = CIImage(color: .white).cropped(to: CGRect(x: 640, y: 0, width: 640, height: 720))
        let source = white.composited(over: CIImage(color: .black).cropped(to: frame))
        let result = bloom.apply(source, time: 0)
        XCTAssertEqual(result.extent, frame)
        XCTAssertEqual(sample(result, x: 639)[0], 81, accuracy: 4)
        XCTAssertEqual(sample(result, x: 619)[0], 23, accuracy: 5)
    }
}
