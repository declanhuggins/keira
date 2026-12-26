// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import SceneInput
import XCTest

final class SceneCompiledAssetTests: XCTestCase {
    func testTextureLimitUsesMipAndPreservesLogicalBoundsWithoutMips() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        try directory.write("mipped.tex", texture())
        var single = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, 3, 4, 2, 4, 2, 0)
        single += Data("TEXB0003\0".utf8) + words(1, .max, 1)
        single += words(4, 2, 0, 0, 32) + Data(repeating: 255, count: 32)
        try directory.write("single.tex", single)
        for name in ["mipped", "single"] {
            guard case let .texture(result) = try archive.visual(at: name, maximumDimension: 2) else {
                return XCTFail("Expected texture")
            }
            XCTAssertEqual(result.logicalSize, CGSize(width: 4, height: 2))
            XCTAssertEqual(result.images.first?.width, 2)
            XCTAssertEqual(result.images.first?.height, 1)
            XCTAssertEqual(result.nearestSampling, name == "single")
        }
        XCTAssertThrowsError(try archive.visual(at: "mipped", maximumDimension: 0))
    }

    func testCurrentPackageAndCompiledFileNamesRespectExactReads() throws {
        let directory = try FixtureDirectory()
        let bytes = package([
            ("scene.json", Data("{}".utf8)),
            ("materials/Sky.JPG.tex", texture()),
            ("materials/veil.tex.tex", texture()),
            ("materials/prior.png.tex", texture()),
            ("prior.png", Data([0]))
        ], version: "PKGV0024")
        let archive = try SceneArchive(manifestURL: directory.write("scene.pkg", bytes))
        XCTAssertEqual(try archive.sceneData(), Data("{}".utf8))
        XCTAssertEqual(try archive.image(at: "sky.jpg").width, 4)
        XCTAssertEqual(try archive.image(at: "veil.tex").width, 4)
        XCTAssertThrowsError(try archive.image(at: "prior.png"))
        XCTAssertThrowsError(try archive.image(at: "../sky.jpg"))
        let invalid = package([("scene.json", bytes), ("../escape", Data())], version: "PKGV0024")
        XCTAssertThrowsError(try SceneArchive(manifestURL: directory.write("invalid.pkg", invalid)))
    }

    func testMipsKeepLogicalSizeAndValidateAllPayloads() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        try directory.write("small.tex", texture())
        guard case let .texture(result) = try archive.visual(at: "small", decodedByteLimit: 8) else {
            return XCTFail("Expected texture")
        }
        XCTAssertEqual(result.logicalSize, CGSize(width: 4, height: 2))
        XCTAssertEqual(result.images.first?.width, 2)
        XCTAssertEqual(result.images.first?.height, 1)
        XCTAssertThrowsError(try archive.visual(at: "small", decodedByteLimit: 7))
        try directory.write("small.tex", texture().dropLast())
        XCTAssertThrowsError(try archive.visual(at: "small", decodedByteLimit: 8))
    }

    func testOptionalAuthoredMipPreservesTransparencyWithinBothBudgets() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        func level(_ side: Int, alpha: CGFloat) throws -> Data {
            let pixels = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                                 bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            pixels.setFillColor(red: 1, green: 0, blue: 0, alpha: alpha)
            pixels.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let bytes = NSMutableData()
            let png = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(png, try XCTUnwrap(pixels.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(png))
            return words(UInt32(side), UInt32(side), 0, 0, UInt32(bytes.length)) + (bytes as Data)
        }
        var file = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, 2, 64, 64, 64, 64, 0)
        file += Data("TEXB0003\0".utf8) + words(1, 13, 2)
        file += try level(64, alpha: 0.75)
        file += try level(32, alpha: 0.25)
        try directory.write("window.tex", file)
        func load(_ total: Int, _ extra: Int) throws -> SceneTextureFrames {
            guard case let .texture(frames) = try archive.visual(at: "window", decodedByteLimit: total,
                                                                 additionalMipLimit: extra) else {
                throw SceneInputError.malformed("expected a still")
            }
            return frames
        }
        let full = 64 * 64 * 4, half = 32 * 32 * 4
        // A loose scene has no estimate for subsequent required resources.
        XCTAssertEqual(archive.suggestedTextureDivisor(for: full + half), 1)
        XCTAssertFalse(archive.canReserveMipBytes(half, within: full + half))
        let packed = package([("scene.json", Data("{}".utf8)), ("window.tex", file)])
        let bundled = try SceneArchive(manifestURL: directory.write("scene.pkg", packed))
        XCTAssertTrue(bundled.canReserveMipBytes(half, within: full + half))
        XCTAssertFalse(bundled.canReserveMipBytes(half, within: full + half - 1))
        XCTAssertNil(try load(full + half, half - 1).halfSizeImage)
        XCTAssertNil(try load(full + half - 1, half).halfSizeImage)
        let result = try load(full + half, half)
        XCTAssertEqual(result.images.count, 1)
        XCTAssertEqual(result.images.first?.width, 64)
        let mip = try XCTUnwrap(result.halfSizeImage)
        XCTAssertEqual(mip.width, 32)
        let bytes = try XCTUnwrap(mip.dataProvider?.data) as Data
        XCTAssertEqual(Int(bytes[3]), 64, accuracy: 1)

        // An odd level rounds down on each successive mip. Keep the
        // unrounded dimensions for positioning the layer on the canvas.
        var odd = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, 2, 128, 128, 65, 65, 0)
        odd += Data("TEXB0003\0".utf8) + words(1, 13, 2)
        odd += try level(65, alpha: 0.75)
        odd += try level(32, alpha: 0.25)
        try directory.write("odd.tex", odd)
        guard case let .texture(frames) = try archive.visual(at: "odd", additionalMipLimit: half) else {
            return XCTFail("Expected a still")
        }
        XCTAssertEqual(frames.logicalSize, CGSize(width: 65, height: 65))
        XCTAssertEqual(frames.halfSizeImage?.width, 32)
        XCTAssertEqual(frames.halfSizeImage?.height, 32)
    }

    func testPackageBudgetPreflightAndThumbnailPreserveAlphaAndLogicalSize() throws {
        let directory = try FixtureDirectory()
        let width = 1025, height = 1024
        let pixels = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        pixels.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        pixels.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let buffer = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(pixels.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var file = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, 2, 2048, 1024, 1025, 1024, 0)
        file += Data("TEXB0003\0".utf8) + words(1, 13, 1, 1025, 1024, 0, 0, UInt32(buffer.length))
        file += buffer as Data
        let contents = package([("scene.json", Data("{}".utf8)), ("a.tex", file), ("b.tex", file)])
        let archive = try SceneArchive(manifestURL: directory.write("scene.pkg", contents))
        let bytes = width * height * 4
        XCTAssertEqual(archive.suggestedTextureDivisor(for: 2 * bytes), 1)
        XCTAssertEqual(archive.suggestedTextureDivisor(for: bytes), 2)
        XCTAssertEqual(archive.suggestedTextureDivisor(for: bytes / 4), 4)
        XCTAssertEqual(try archive.image(at: "a").width, width)
        guard case let .texture(result) = try archive.visual(at: "a", decodedByteLimit: bytes, preferredDivisor: 2)
        else { return XCTFail("Expected thumbnail") }
        let page = try XCTUnwrap(result.images.first)
        XCTAssertEqual(result.logicalSize, CGSize(width: width, height: height))
        XCTAssertLessThanOrEqual(page.width, 513)
        XCTAssertLessThanOrEqual(page.height, 512)
        let rgba = try XCTUnwrap(page.dataProvider?.data) as Data
        XCTAssertEqual(Int(rgba[3]), 128, accuracy: 2)
        XCTAssertThrowsError(try archive.visual(at: "a", decodedByteLimit: 16, preferredDivisor: 2))
        XCTAssertThrowsError(try archive.visual(at: "a", preferredDivisor: 0))
    }

    func testUntimedGridUsesNormalizedCycleAndRescalesBounds() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        var file = texture(flags: 4)
        file += Data("TEXS0003\0".utf8) + words(2, 2, 2)
        file += cell(0, 0, 2, 2, duration: 0)
        file += cell(2, 0, 2, 2, duration: 0)
        try directory.write("sheet.tex", file)
        guard case let .texture(result) = try archive.visual(at: "sheet", decodedByteLimit: 8) else {
            return XCTFail("Expected texture")
        }
        XCTAssertEqual(result.frames.map(\.duration), [0.5, 0.5])
        XCTAssertEqual(result.frames.last?.rect, CGRect(x: 1, y: 0, width: 1, height: 1))
        XCTAssertEqual(result.frames.last?.displaySize, CGSize(width: 2, height: 2))
    }

    func testFractionalCellsRecoverOnlyACompleteRegularGrid() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        let beginning = texture(flags: 4) + Data("TEXS0003\0".utf8) + words(3, 1, 2)
        let first = beginning + cell(0, 0, 1.334, 2) + cell(1.334, 0, 1.334, 2)
        try directory.write("grid.tex", first + cell(0, 2, 1.334, 2))
        let sheet = try archive.texture(at: "grid")
        XCTAssertEqual(sheet.frames.last?.rect, CGRect(x: 3, y: 0, width: 1, height: 2))
        try directory.write("grid.tex", first + cell(0, 3, 1.334, 2))
        XCTAssertThrowsError(try archive.texture(at: "grid"))
    }

    func testVolumeLookupTableAsHorizontalRaster() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        try directory.write("source.tex", texture())
        let buffer = NSMutableData()
        let dst = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dst, try archive.image(at: "source"), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        var file = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, 66, 2, 2, 4, 2, 2, 0)
        file += Data("TEXB0004\0".utf8) + words(1, 13, 0, 1, 2, 2)
        let payload = words(0, 0, UInt32(buffer.length)) + (buffer as Data)
        try directory.write("lookup.tex", file + words(2) + payload)
        XCTAssertEqual(try archive.image(at: "lookup").width, 4)
        try directory.write("lookup.tex", file + words(7) + payload)
        XCTAssertThrowsError(try archive.texture(at: "lookup"))
    }

    func testBoundedFLACRequiresMetadataAndLocalFrameSync() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        let metadata = Data("fLaC".utf8) + Data([128, 0, 0, 34]) + Data(repeating: 0, count: 34)
        let framed = metadata + Data([255, 248, 1, 2, 3, 4])
        try directory.write("clip.flac", framed)
        XCTAssertEqual(try archive.soundData(at: "clip.flac", remaining: framed.count), framed)
        XCTAssertThrowsError(try archive.soundData(at: "clip.flac", remaining: framed.count - 1))
        try directory.write("clip.flac", metadata)
        XCTAssertThrowsError(try archive.soundData(at: "clip.flac", remaining: 512))
        try directory.write("clip.flac", metadata + Data("https://example.invalid".utf8))
        XCTAssertThrowsError(try archive.soundData(at: "clip.flac", remaining: 512))
    }

    private func texture(flags: UInt32 = 0) -> Data {
        var bytes = Data("TEXV0005\0TEXI0001\0".utf8) + words(0, flags, 4, 2, 4, 2, 0)
        bytes += Data("TEXB0003\0".utf8) + words(1, .max, 2)
        bytes += words(4, 2, 0, 0, 32) + Data(repeating: 255, count: 32)
        bytes += words(2, 1, 0, 0, 8) + Data(repeating: 255, count: 8)
        return bytes
    }

    private func cell(_ x: Float, _ y: Float, _ w: Float, _ h: Float, duration: Float = 0.1) -> Data {
        words(0, duration.bitPattern, x.bitPattern, y.bitPattern, w.bitPattern, 0, 0, h.bitPattern)
    }
}
