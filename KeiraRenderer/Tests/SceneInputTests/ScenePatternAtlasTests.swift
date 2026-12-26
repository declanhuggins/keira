// SPDX-License-Identifier: MIT
import Foundation
import SceneInput
import XCTest

final class ScenePatternAtlasTests: XCTestCase {
    func testStandaloneAnimationLayoutAndLimits() throws {
        let folder = try FixtureDirectory()
        let url = try folder.write("scene.json", "{}")
        let archive = try SceneArchive(manifestURL: url, generateNoiseFields: true)
        for (path, count, width, height) in [
            ("particle/fog/fog1", 64, 128, 128),
            ("materials/particle/nature/rosepetals.tex", 5, 102, 128),
            ("particle/nature/leaves2", 30, 85, 102),
            ("particle/debris/debris1", 8, 128, 128),
            ("particle/lightning/lightning3", 50, 204, 102)
        ] {
            let atlas = try archive.texture(at: path)
            let image = try XCTUnwrap(atlas.images.first)
            let page = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            XCTAssertEqual(atlas.frames.count, count)
            XCTAssertEqual(atlas.frames.reduce(0) { $0 + $1.duration }, 1, accuracy: 0.00001)
            for frame in atlas.frames {
                XCTAssertTrue(page.contains(frame.rect))
                XCTAssertEqual(frame.displaySize, CGSize(width: width, height: height))
                XCTAssertEqual(frame.rect.size, frame.displaySize)
                XCTAssertEqual(frame.imageIndex, 0)
            }
            XCTAssertThrowsError(try archive.visual(at: path, decodedByteLimit: image.bytesPerRow * image.height - 1))
            XCTAssertThrowsError(try archive.visual(at: path, maximumDimension: image.width - 1))
        }
    }

    func testStandaloneCatalogIsOptInAndRespectsOverrides() throws {
        let folder = try FixtureDirectory()
        let url = try folder.write("scene.json", "{}")
        let path = "particle/light/light_shafts_6"
        let desktop = try SceneArchive(manifestURL: url, generateNoiseFields: true)
        let image = try XCTUnwrap(desktop.texture(at: path).images.first)
        XCTAssertEqual(image.width, 128)
        XCTAssertEqual(image.height, 512)
        XCTAssertEqual(image.bitsPerPixel, 16)
        XCTAssertThrowsError(try desktop.texture(at: "particle/light/light_shafts_66"))
        XCTAssertThrowsError(try SceneArchive(manifestURL: url).texture(at: path))
        let strict = try SceneArchive(manifestURL: url, requireOriginalFields: true, generateNoiseFields: true)
        XCTAssertThrowsError(try strict.texture(at: path))
        _ = try folder.write("materials/" + path + ".tex", "malformed local override")
        let local = try SceneArchive(manifestURL: url, generateNoiseFields: true)
        XCTAssertThrowsError(try local.texture(at: path))
    }

    func testFogEvolvesWithoutLargeBrightnessSteps() throws {
        let folder = try FixtureDirectory()
        let url = try folder.write("scene.json", "{}")
        let archive = try SceneArchive(manifestURL: url, generateNoiseFields: true)
        let atlas = try archive.texture(at: "particle/fog/fog1")
        let image = try XCTUnwrap(atlas.images.first)
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        var previous = Data()
        var brightness = [Double]()
        for frame in atlas.frames {
            var cell = Data()
            for y in Int(frame.rect.minY)..<Int(frame.rect.maxY) {
                let start = y * image.bytesPerRow + Int(frame.rect.minX)
                cell.append(data[start..<(start + Int(frame.rect.width))])
            }
            XCTAssertNotEqual(cell, previous)
            previous = cell
            brightness.append(Double(cell.reduce(0) { $0 + Int($1) }) / Double(cell.count))
        }
        for (a, b) in zip(brightness, brightness.dropFirst() + brightness.prefix(1)) {
            XCTAssertTrue((9...17).contains(a))
            XCTAssertLessThan(abs(a - b), 1)
        }
    }
}
