// SPDX-License-Identifier: MIT
import Foundation
import SceneInput
import XCTest

final class SceneUtilityTextureTests: XCTestCase {
    func testOriginalOnlyModeRejectsGeneratedFields() throws {
        let root = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: root.write("scene.json", "{}"), requireOriginalFields: true)
        for path in ["util/noise", "util/perlin_256", "util/clouds_256", "pattern/voronoi",
                     "gradient/gradient_iridescent"] {
            XCTAssertThrowsError(try archive.visual(at: path)) { error in
                XCTAssertTrue(error is SharedFieldError)
                XCTAssertEqual(error.localizedDescription, "Missing scene resource \(path).")
            }
        }
        XCTAssertThrowsError(try archive.visual(at: "custom/noise")) { error in
            XCTAssertEqual(error as? SceneInputError, .missing("custom/noise"))
        }
        XCTAssertNoThrow(try archive.visual(at: "util/white"))
    }

    func testStandaloneFieldsRespectLimitsAndStrictOverride() throws {
        let root = try FixtureDirectory()
        let url = try root.write("scene.json", "{}")
        let strict = try SceneArchive(manifestURL: url, requireOriginalFields: true, generateNoiseFields: true)
        let desktop = try SceneArchive(manifestURL: url, generateNoiseFields: true)
        XCTAssertThrowsError(try desktop.texture(at: "util/unknown_256"))
        XCTAssertThrowsError(try desktop.texture(at: "custom/noise"))
        for path in ["util/noise", "util/clouds_256", "util/perlin_256", "util/uniform_256"] {
            XCTAssertThrowsError(try strict.texture(at: path))
            XCTAssertThrowsError(try desktop.visual(at: path, decodedByteLimit: 262143))
            XCTAssertThrowsError(try desktop.visual(at: path, maximumDimension: 255))
            let value = try desktop.texture(at: path)
            XCTAssertEqual(value.generatedNoise, path == "util/noise")
            XCTAssertTrue(value.repeatsAtEdges)
            let image = try XCTUnwrap(value.images.first)
            XCTAssertEqual(image.width, 256)
            XCTAssertEqual(image.height, 256)
            let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
            XCTAssertGreaterThan(Set(bytes).count, 128)
            if path == "util/clouds_256" {
                for i in stride(from: 0, to: bytes.count, by: 252) {
                    XCTAssertEqual(bytes[i], bytes[i + 1])
                    XCTAssertEqual(bytes[i], bytes[i + 2])
                    XCTAssertEqual(bytes[i + 3], 255)
                }
            }
        }
    }

    func testNoiseDetailAndCloudSeams() throws {
        let root = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: root.write("scene.json", "{}"), generateNoiseFields: true)
        func bytes(_ name: String) throws -> Data {
            let frames = try archive.texture(at: name)
            return try XCTUnwrap(frames.images.first?.dataProvider?.data) as Data
        }
        let noise = try bytes("util/noise")
        let clouds = try bytes("util/clouds_256")
        // The lowest grain scale samples only the neighborhood of the
        // repeat boundary. A dark patch here suppresses high-exponent grain.
        let corners = [0, 255, 255 * 256, 256 * 256 - 1]
        let values = corners.map { index in
            (0...2).reduce(0.0) { $0 + Double(noise[4 * index + $1]) / 3 }
        }
        XCTAssertGreaterThan(values.reduce(0, +) / 4, 130)
        XCTAssertGreaterThan(try XCTUnwrap(values.max()) - XCTUnwrap(values.min()), 30)
        func rms(_ data: Data, _ start: Int, _ stride: Int, _ delta: Int) -> Double {
            var sum = 0.0
            for i in 0..<256 {
                let index = start + i * stride
                let difference = Double(data[4 * index]) - Double(data[4 * (index + delta)])
                sum += difference * difference
            }
            return sqrt(sum / 256)
        }
        XCTAssertLessThan(rms(clouds, 0, 256, 255), 5)
        XCTAssertLessThan(rms(clouds, 0, 1, 255 * 256), 5)
        XCTAssertGreaterThan(rms(clouds, 0, 256, 128), 35)
        XCTAssertGreaterThan(rms(noise, 0, 256, 1), 80)
    }

    func testNoiseFieldsNeverReplaceAnAuthoredResource() throws {
        let root = try FixtureDirectory()
        let assets = try FixtureDirectory()
        let url = try root.write("scene.json", "{}")
        let shared = try assets.write("anchor.json", "{}").deletingLastPathComponent()
        let owner = try SceneArchive(manifestURL: url, assetsURL: shared, generateNoiseFields: true)
        let standalone = try SceneArchive(manifestURL: url, generateNoiseFields: true)
        _ = try assets.write("materials/util/noise.tex", "invalid")
        _ = try root.write("materials/util/clouds_256.tex", "invalid")
        XCTAssertThrowsError(try owner.texture(at: "util/noise"))
        XCTAssertThrowsError(try standalone.texture(at: "util/clouds_256"))
        XCTAssertNoThrow(try standalone.texture(at: "util/noise"))
    }

    func testNeutralSamplers() throws {
        let root = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: root.write("scene.json", "{}"))
        let samples: [(String, [UInt8])] = [
            ("util/white", [255,255,255,255]), ("Materials/Util/Black.tex", [0,0,0,255]),
            ("util/noflow", [127,127,0,255]), ("util/flatnormal", [255,127,0,127])
        ]
        for (path, expected) in samples {
            let frames = try archive.texture(at: path)
            let first = try XCTUnwrap(frames.images.first)
            XCTAssertEqual(first.width, path == "util/flatnormal" ? 16 : 32)
            XCTAssertEqual(first.width, first.height)
            let bytes = try XCTUnwrap(first.dataProvider?.data) as Data
            XCTAssertEqual(Array(bytes.prefix(4)), expected)
            XCTAssertTrue(frames.repeatsAtEdges)
        }
        XCTAssertThrowsError(try archive.visual(at: "util/white", decodedByteLimit: 4095))
        XCTAssertThrowsError(try archive.visual(at: "util/white", maximumDimension: 31))
        XCTAssertThrowsError(try archive.texture(at: "../util/white"))
        XCTAssertThrowsError(try archive.texture(at: "unrelated/util/white"))
        _ = try root.write("materials/util/white.tex", "invalid")
        XCTAssertThrowsError(try archive.texture(at: "util/white"))
    }
}
