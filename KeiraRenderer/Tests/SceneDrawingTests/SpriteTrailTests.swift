// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SpriteTrailTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    func testTrailUsesVelocityAndLimitsLengthAlongMotion() throws {
        let bindings = try Bindings([:])
        let trail = try SpriteTrail(["length": 0.1, "minlength": 1, "maxlength": 4], bindings: bindings)
        XCTAssertEqual(trail.stretch(at: 0), 1)
        XCTAssertEqual(trail.stretch(at: 15), 1.5)
        XCTAssertEqual(trail.stretch(at: 80), 4)
        XCTAssertThrowsError(try SpriteTrail(["length": -1], bindings: bindings))
        XCTAssertThrowsError(try SpriteTrail(["minlength": 4, "maxlength": 3], bindings: bindings))
        let system = try fixture(renderer: ["name": "spritetrail", "length": 1, "maxlength": 4], speed: 12)
        let pixels = try render(system, time: 1)
        XCTAssertEqual(red(pixels, 64, 40), 255)
        XCTAssertEqual(red(pixels, 52, 50), 0)
        XCTAssertEqual(red(pixels, 70, 40), 0)
    }

    func testControlPointForceInLocalCoordinatesAndAfterSeeking() throws {
        let system = try fixture(renderer: ["name": "sprite"], attraction: 32)
        let reference = try render(system, time: 1, pointer: CGPoint(x: 60, y: 40))
        XCTAssertEqual(red(reference, 52, 40), 255)
        XCTAssertEqual(red(reference, 40, 40), 0)
        let absent = try render(system, time: 1)
        XCTAssertEqual(red(absent, 40, 40), 255)
        XCTAssertEqual(absent, try render(system, time: 1, pointer: CGPoint(x: 200, y: 40)))
        _ = try render(system, time: 0.5, pointer: CGPoint(x: 22, y: 40))
        XCTAssertEqual(try render(system, time: 1, pointer: CGPoint(x: 60, y: 40)), reference)
    }

    func testRepulsionAndInvalidPointReferences() throws {
        let bindings = try Bindings([:])
        let spec: Object = ["controlpoint": [["id": 3, "offset": "25 0 0"] as Object]]
        let attraction = try ParticleAttraction(["controlpoint": 3, "scale": -40, "threshold": 50],
                                                system: spec, bindings: bindings)
        XCTAssertEqual(attraction.acceleration(at: .zero, pointer: nil).x, -20)
        XCTAssertThrowsError(try ParticleAttraction(["controlpoint": 7], system: spec, bindings: bindings))
        XCTAssertThrowsError(try ParticleAttraction(["threshold": -1], system: spec, bindings: bindings))
    }

    private func fixture(renderer: Object, speed: Double = 0, attraction: Double? = nil) throws -> SpriteSystem {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try context.writePNGRepresentation(of: image, to: directory.appending(path: "stamp.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        var operators: [Object] = [["name": "movement"]]
        if let attraction {
            operators.append(["name": "controlpointattract", "controlpoint": 1, "threshold": 100, "scale": attraction])
        }
        let setup: Object = [
            "renderer": [renderer], "material": "stamp.png", "operator": operators,
            "controlpoint": [["id": 1, "flags": 1]],
            "emitter": [["name": "boxrandom", "instantaneous": 1, "rate": 0] as Object],
            "initializer": [["name": "lifetimerandom", "min": 3] as Object,
                            ["name": "velocityrandom", "min": "\(speed) 0 0"]]
        ]
        let url = directory.appending(path: "layer.json")
        try JSONSerialization.data(withJSONObject: setup).write(to: url)
        return try SpriteSystem("layer.json", layer: [:], resources: SceneResources(SceneArchive(manifestURL: url)),
                                bindings: Bindings([:]))
    }

    private func render(_ system: SpriteSystem, time: Double, pointer: CGPoint? = nil) throws -> [UInt8] {
        let bounds = CGRect(x: 0, y: 0, width: 80, height: 80)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        XCTAssertTrue(try system.draw(system.material.texture.first, time: time,
                                      transform: CGAffineTransform(translationX: 40, y: 40), blend: .normal,
                                      canvas: &canvas, pointer: pointer))
        var pixels = [UInt8](repeating: 0, count: 80 * 80 * 4)
        context.render(canvas, toBitmap: &pixels, rowBytes: 320, bounds: bounds, format: .RGBA8, colorSpace: nil)
        return pixels
    }

    private func red(_ pixels: [UInt8], _ x: Int, _ y: Int) -> UInt8 { pixels[4 * (y * 80 + x)] }
}
