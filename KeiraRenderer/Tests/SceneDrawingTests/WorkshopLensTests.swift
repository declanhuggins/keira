// SPDX-License-Identifier: MIT
import CoreImage
import Metal
import XCTest
@testable import SceneDrawing

final class WorkshopLensTests: XCTestCase {
    private let rect = CGRect(x: 0, y: 0, width: 64, height: 32)
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private let context = CIContext(options: [.cacheIntermediates: false])

    private func ramp() -> CIImage {
        var row = Data()
        for x in 0..<64 {
            let gray = UInt8(x * 4)
            row.append(contentsOf: [gray, gray, gray, 255])
        }
        var bytes = Data()
        for _ in 0..<32 { bytes.append(row) }
        return CIImage(bitmapData: bytes, bytesPerRow: 256, size: rect.size, format: .RGBA8, colorSpace: space)
    }

    private func pixels(_ image: CIImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 64 * 32 * 4)
        context.render(image, toBitmap: &bytes, rowBytes: 256, bounds: rect, format: .RGBA8, colorSpace: space)
        return bytes
    }

    func testMaskUsesRedAndInvertsOnlyWhenPresent() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try SurfaceRenderer()
        let input = ramp()
        let frame = WorkshopFrame(rect: rect, values: ["distorsion1": .white], time: 0, pointer: .zero)
        func draw(_ color: CIColor?, invert: Bool) throws -> [UInt8] {
            let mask = color.map { Texture(CIImage(color: $0).cropped(to: rect)) }
            return try pixels(renderer.workshopLens(input, frame: frame, flags: ["INVERT": invert ? 1 : 0], mask: mask))
        }
        let warped = try draw(nil, invert: false)
        let unwarped = try draw(.green, invert: false)
        XCTAssertTrue(try draw(.red, invert: false) == warped)
        XCTAssertTrue(try draw(nil, invert: true) == warped)
        XCTAssertTrue(try draw(.red, invert: true) == unwarped)
        XCTAssertTrue(try draw(.green, invert: true) == warped)
        XCTAssertEqual(Int(unwarped[48 * 4]), 192, accuracy: 1)
        XCTAssertGreaterThan(warped[48 * 4], unwarped[48 * 4])
    }

    func testAspectDispersionAndIdleFrame() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try SurfaceRenderer()
        let input = ramp()
        var values: [String: Vector] = ["distorsion2": .white]
        func draw(_ type: Double) throws -> CIImage {
            let frame = WorkshopFrame(rect: rect, values: values, time: 0, pointer: .zero)
            return try renderer.workshopLens(input, frame: frame, flags: ["TYPE": type], mask: nil)
        }
        let sample = (16 * 64 + 52) * 4
        let spherical = try pixels(draw(0)), anamorphic = try pixels(draw(1))
        XCTAssertGreaterThan(spherical[sample], anamorphic[sample])
        values = ["chromaticaberration": .white]
        let split = try pixels(draw(0))
        XCTAssertGreaterThan(split[sample], split[sample + 2])
        values["general"] = .zero
        XCTAssertTrue(try draw(0) === input)
        values = [:]
        XCTAssertTrue(try draw(1) === input)
        values = ["focuslength": Vector(repeating: 2)]
        XCTAssertEqual(Int(try pixels(draw(0))[sample]), 167, accuracy: 1)
        values = ["center": Vector(0.5, 0.4, 0, 0)]
        XCTAssertGreaterThan(try pixels(draw(1))[sample], 208)
    }

    func testDispersionRespectsTransparentEdges() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try SurfaceRenderer()
        let stripe = CIImage(color: .white).cropped(to: CGRect(x: 12, y: 0, width: 40, height: 32))
        let input = stripe.composited(over: CIImage(color: .clear).cropped(to: rect))
        let frame = WorkshopFrame(rect: rect, values: ["chromaticaberration": .white], time: 0, pointer: .zero)
        let result = try pixels(renderer.workshopLens(input, frame: frame, flags: [:], mask: nil))
        for i in stride(from: 0, to: result.count, by: 4) {
            let alpha = result[i + 3]
            XCTAssertLessThanOrEqual(max(result[i], result[i + 1], result[i + 2]), alpha)
        }
        XCTAssertEqual(result[52 * 4 + 3], 0)
        XCTAssertEqual(result[51 * 4 + 3], 255)
    }
}
