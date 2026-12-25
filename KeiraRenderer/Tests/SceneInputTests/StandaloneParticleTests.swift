// SPDX-License-Identifier: MIT

import CoreImage
import XCTest
@testable import SceneInput

final class StandaloneParticleTests: XCTestCase {
    private func pixels(_ path: String, width: Int = 64, height: Int = 64) throws -> [UInt8] {
        let image = CIImage(cgImage: try XCTUnwrap(StandaloneParticle.image(path)))
        XCTAssertEqual(image.extent, CGRect(x: 0, y: 0, width: width, height: height))
        let context = CIContext(options: [.workingColorSpace: NSNull(), .useSoftwareRenderer: true])
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 4,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBA8, colorSpace: nil)
        }
        return bytes
    }

    func testExplicitNamesOnly() throws {
        XCTAssertEqual(try pixels("MATERIALS/Particle/HALO.TEX"), try pixels("particle/halo"))
        for path in ["halo", "other/particle/halo", "../particle/halo", "particle/halo.png",
                     "particle/halo.tex.tex", "particle/halo_7", "particle/ring",
                     "particle/sharp_halo", "particle/fog/fog1"] {
            XCTAssertNil(StandaloneParticle.image(path))
        }
    }

    func testRoundSpritesPremultiplyOnce() throws {
        for name in ["halo", "halo_2", "halo_3", "halo_4", "halo_6"] {
            let side = ["halo_4", "halo_6"].contains(name) ? 128 : 64
            let bytes = try pixels("particle/" + name, width: side, height: side)
            let middle = (side * side / 2 + side / 2) * 4
            XCTAssertEqual(bytes[3], 0, name)
            XCTAssertGreaterThan(bytes[middle + 3], 200, name)
            let fringe = try XCTUnwrap(stride(from: 0, to: bytes.count, by: 4).first {
                (32...215).contains(bytes[$0 + 3])
            })
            for channel in 0...2 {
                XCTAssertEqual(Int(bytes[fringe + channel]), Int(bytes[fringe + 3]), accuracy: 1, name)
            }
        }
    }

    func testHollowRim() throws {
        let bytes = try pixels("particle/halo_5")
        XCTAssertLessThan(bytes[(32 * 64 + 32) * 4 + 3], 5)
        XCTAssertGreaterThan(bytes[(32 * 64 + 10) * 4 + 3], 180)
        XCTAssertEqual(bytes[3], 0)
    }

    func testColoredSprite() throws {
        let dot = try pixels("particle/chromaticdot")
        XCTAssertTrue(stride(from: 0, to: dot.count, by: 4).allSatisfy {
            dot[$0 + 1] == dot[$0 + 2] && dot[$0 + 3] == 255
        })
        XCTAssertTrue(stride(from: 0, to: dot.count, by: 4).contains { dot[$0] != dot[$0 + 1] })
    }

    func testVerticalProfiles() throws {
        for path in ["particle/drop", "particle/beam/beam_1", "particle/beam/beam_2"] {
            let bytes = try pixels(path, width: 32, height: 128)
            XCTAssertEqual(bytes[3], 0)
            XCTAssertGreaterThan(bytes[(64 * 32 + 15) * 4 + 3], 120)
            XCTAssertNil(StandaloneParticle.image(path, maximumDimension: 127))
            XCTAssertNil(StandaloneParticle.image(path, budget: 16383))
        }
    }

    func testParticleLimits() {
        XCTAssertNil(StandaloneParticle.image("particle/halo", budget: 16383))
        XCTAssertNil(StandaloneParticle.image("particle/halo_6", maximumDimension: 127))
    }
}
