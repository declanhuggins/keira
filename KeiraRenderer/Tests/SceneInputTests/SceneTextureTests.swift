// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import SceneInput
import XCTest

final class SceneTextureTests: XCTestCase {
    func testModelToMaterialToPackedTextureWithPadding() throws {
        let dir = try FixtureDirectory()
        let color = Data([230, 70, 40, 255, 0, 0, 0, 0])
        let file = package([
            ("scene.json", Data("{}".utf8)),
            ("models/cloud.json", Data(#"{"material":"materials/cloud.json"}"#.utf8)),
            ("materials/cloud.json", Data(#"{"passes":[{"textures":["cloud",null]}]}"#.utf8)),
            ("materials/cloud.tex", texture(color, width: 2, visibleWidth: 1))
        ], version: "PKGV0001")
        let archive = try SceneArchive(manifestURL: dir.write("scene.pkg", file))
        let image = try archive.image(at: "models/cloud.json")
        XCTAssertEqual(image.width, 1)
        XCTAssertEqual(image.height, 1)
        XCTAssertEqual(image.bytesPerRow, 4)
        XCTAssertEqual(try XCTUnwrap(image.dataProvider?.data) as Data, Data(color.prefix(4)))
        let direct = try archive.image(at: "cloud")
        XCTAssertEqual(direct.width, image.width)
        let frame = try archive.texture(at: "cloud")
        XCTAssertEqual(frame.logicalSize, CGSize(width: 1, height: 1))
        XCTAssertEqual(frame.pageSize, CGSize(width: 2, height: 1))
    }

    func testReducedMipKeepsItsOriginalPhysicalPageForLayerPlacement() throws {
        let dir = try FixtureDirectory()
        let first = texture(Data(repeating: 0, count: 32), format: 7, width: 8,
                            height: 8, visibleWidth: 6, levels: 2)
        let small = words(4, 4, 0, 0, 8) + Data(repeating: 0, count: 8)
        _ = try dir.write("materials/padded.tex", first + small)
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", Data("{}".utf8)))
        guard case let .texture(page) = try archive.visual(at: "padded", decodedByteLimit: 128) else {
            return XCTFail("Expected a static image")
        }
        XCTAssertEqual(page.images.first?.width, 3)
        XCTAssertEqual(page.logicalSize, CGSize(width: 6, height: 8))
        XCTAssertEqual(page.pageSize, CGSize(width: 8, height: 8))
    }

    func testNearestSamplingAndAddressModeAreIndependent() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        for flags: UInt32 in [0, 1, 2, 3, 8, 9] {
            let name = "sample\(flags).tex"
            try dir.write(name, texture(Data([60, 90, 120, 255]), flags: flags))
            let surface = try archive.texture(at: name)
            XCTAssertEqual(surface.nearestSampling, flags & 1 != 0)
            XCTAssertEqual(surface.repeatsAtEdges, flags < 2)
        }
    }

    func testRasterAndEmbeddedPNG() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        let bitmap = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        bitmap.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let buffer = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(bitmap.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        try dir.write("test.png", buffer as Data)
        try dir.write("embed.tex", texture(buffer as Data, version: 4))
        XCTAssertEqual(try archive.image(at: "test.png").width, 1)
        XCTAssertEqual(try archive.image(at: "embed.tex").height, 1)
        try dir.write("unsafe.png", #"<svg><image href="https://example.invalid"/></svg>"#)
        XCTAssertThrowsError(try archive.image(at: "unsafe.png"))
    }

    func testEmbeddedRGBProfileCannotChangeShaderChannels() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let color = try XCTUnwrap(CGColor(colorSpace: space, components: [0.25, 0.5, 0.75, 1]))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let buffer = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let embedded = try decode(texture(buffer as Data))
        for (actual, expected) in zip(embedded, [64, 128, 191, 255]) {
            XCTAssertEqual(Int(actual), expected, accuracy: 1)
        }
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        try dir.write("original.png", buffer as Data)
        let standalone = try XCTUnwrap(archive.image(at: "original.png").dataProvider?.data) as Data
        XCTAssertGreaterThan(standalone[0], embedded[0] + 35)
    }

    func testLZ4AndGrayChannels() throws {
        // A single LZ4 sequence with four literal bytes and no match.
        let literals = Data([0x40, 23, 50, 128, 255])
        let unpacked = try decode(texture(literals, version: 2, raw: 4))
        XCTAssertEqual(Array(unpacked), [23, 50, 128, 255])
        let gray = try decode(texture(Data([10, 11]), format: 9, width: 2, version: 1))
        XCTAssertEqual(Array(gray), [10, 11])
        let mask = try decode(texture(Data([45, 128]), format: 8))
        XCTAssertEqual(Array(mask), [45, 128])
    }

    func testAnimatedRastersRetainAllFramesInsideAndOutsideTEX() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        let buffer = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, "com.compuserve.gif" as CFString, 2, nil))
        for color in [Data([255, 0, 0, 255]), Data([0, 255, 0, 255])] {
            try dir.write("frame.tex", texture(color))
            CGImageDestinationAddImage(destination, try archive.image(at: "frame.tex"), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        try dir.write("materials/motion.gif", buffer as Data)
        try dir.write("embedded.tex", texture(buffer as Data))
        XCTAssertEqual(try archive.data(at: "materials/motion.gif"), buffer as Data)
        for path in ["motion", "embedded.tex"] {
            let animation = try archive.texture(at: path)
            XCTAssertEqual(animation.frames.map(\.imageIndex), [0, 1])
            XCTAssertEqual(animation.images.count, 2)
            XCTAssertThrowsError(try archive.visual(at: path, decodedByteLimit: 7))
            XCTAssertThrowsError(try archive.image(at: path))
        }
    }

    func testRawPixelsCanMatchJPEGSignature() throws {
        let rgba = Data([255, 216, 255, 255])
        XCTAssertEqual(try decode(texture(rgba)), rgba)
    }

    func testOnlyTopLevelIsExposedButAllMipRangesAreValidated() throws {
        let rgba = Data([22, 23, 24, 255, 35, 36, 37, 255])
        let next = words(1, 1, 0, 0, 4) + Data([255, 255, 255, 255])
        let file = texture(rgba, width: 2, levels: 2) + next
        XCTAssertEqual(try decode(file), rgba)
        XCTAssertThrowsError(try decode(file.dropLast()))
        XCTAssertThrowsError(try decode(texture(rgba, width: 2, levels: 2) + words(3, 1, 0, 0, 4) + Data([0, 0, 0, 0])))
    }

    func testBC1InterpolationTransparencyAndPartialBlock() throws {
        let color = Data([0, 248, 31, 0, 0xe4, 0, 0, 0])
        let transparent = Data([0, 0, 255, 255, 3, 0, 0, 0])
        let rgba = try decode(texture(color + transparent, format: 7, width: 5))
        XCTAssertEqual(Array(rgba), [
            255, 0, 0, 255, 0, 0, 255, 255, 170, 0, 85, 255, 85, 0, 170, 255, 0, 0, 0, 0
        ])
    }

    func testExplicitAndInterpolatedAlpha() throws {
        // Reversed color endpoints still give opaque four-color interpolation
        // in BC2 and BC3. Color index 3 is two thirds white.
        let colors = Data([0, 0, 255, 255, 255, 255, 255, 255])
        let sharp = Data([0xa5, 0, 0, 0, 0, 0, 0, 0]) + colors
        XCTAssertEqual(Array(try decode(texture(sharp, format: 6, width: 2))),
                       [170, 170, 170, 85, 170, 170, 170, 170])
        let smooth = Data([255, 0, 0x3a, 0, 0, 0, 0, 0]) + colors
        XCTAssertEqual(Array(try decode(texture(smooth, format: 4, width: 2))),
                       [170, 170, 170, 218, 170, 170, 170, 36])
        let extremes = Data([20, 60, 0x3e, 0, 0, 0, 0, 0]) + colors
        XCTAssertEqual(Array(try decode(texture(extremes, format: 4, width: 2))),
                       [170, 170, 170, 0, 170, 170, 170, 255])
    }

    func testRejectsMalformedPayloadsBeforeDecoding() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        let normal = Data([0, 1, 2, 255])
        let invalid: [Data] = [
            texture(normal, width: .max), texture(normal, visibleWidth: 2),
            texture(normal, width: 16384, height: 16384), texture(normal, width: 0),
            texture(normal, version: 9), texture(normal, format: 67),
            texture(normal, format: 7), texture(normal, raw: .max),
            texture(Data([0x40]) + normal, raw: 3), texture(normal, raw: 16),
            texture(normal) + Data([0]), texture(normal).dropLast()
        ]
        for (index, bytes) in invalid.enumerated() {
            try dir.write("test.tex", bytes)
            XCTAssertThrowsError(try archive.image(at: "test.tex"), "case \(index)")
        }
        try dir.write("material.json", #"{"material":"material.json"}"#)
        XCTAssertThrowsError(try archive.image(at: "material.json"))
    }

    private func decode(_ bytes: Data) throws -> Data {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        try dir.write("test.tex", bytes)
        let image = try archive.image(at: "test.tex")
        return try XCTUnwrap(image.dataProvider?.data) as Data
    }

    private func texture(
        _ bytes: Data, format: UInt32 = 0, width: UInt32 = 1, height: UInt32 = 1, visibleWidth: UInt32? = nil,
        version: Int = 3, raw: UInt32 = 0, levels: UInt32 = 1, flags: UInt32 = 0
    ) -> Data {
        var file = Data("TEXV0005\0TEXI0001\0".utf8)
        file += words(format, flags, width, height, visibleWidth ?? width, height, 0)
        file += Data("TEXB000\(version)\0".utf8)
        file += words(1)
        if version >= 3 { file += words(.max) }
        if version >= 4 { file += words(0) }
        file += words(levels, width, height)
        if version >= 2 { file += words(raw > 0 ? 1 : 0, raw) }
        return file + words(UInt32(bytes.count)) + bytes
    }
}
