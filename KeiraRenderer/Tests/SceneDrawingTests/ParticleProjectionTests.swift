// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import simd
import XCTest
@testable import SceneDrawing

final class ParticleProjectionTests: XCTestCase {
    // Positive Z is forward. The Metal viewport flips Y as in SceneWorldCamera.
    private let size = CGSize(width: 200, height: 100)
    private func camera(z: Double, scale: Double = 1) -> WorldParticleProjection {
        let clip = simd_float4x4(rows: [SIMD4(0.5, 0, 0, 0), SIMD4(0, -1, 0, 0),
                                       SIMD4(0, 0, 1.01, -0.101), SIMD4(0, 0, 1, 0)])
        return WorldParticleProjection(clip: clip, size: size, z: z, zScale: scale)
    }

    func testProjectionSizeTranslationDepthAndClipping() throws {
        let view = camera(z: 2, scale: 2)
        let layer = CGAffineTransform(translationX: 0.5, y: 0.5)
        let near = try XCTUnwrap(view.billboard(at: Vector(0.5, 0, 0, 0), velocity: nil, transform: layer))
        XCTAssertEqual(near.placement.tx, 125)
        XCTAssertEqual(near.placement.ty, 62.5)
        XCTAssertEqual(near.placement.a, 25)
        XCTAssertEqual(near.placement.d, 25)
        let far = try XCTUnwrap(view.billboard(at: Vector(0.5, 0, 1, 0), velocity: nil, transform: layer))
        XCTAssertEqual(far.placement.tx, 112.5)
        XCTAssertEqual(far.placement.ty, 56.25)
        XCTAssertEqual(far.placement.a, 12.5)
        let child = view.child(offset: 1, scale: 3)
        XCTAssertEqual(child.billboard(at: Vector(0.5, 0, 0, 0), velocity: nil, transform: layer)?.placement,
                       far.placement)
        for z in [-2.0, -1.0, -0.99, 10, .infinity, .nan] {
            XCTAssertNil(view.billboard(at: Vector(0, 0, z, 0), velocity: nil, transform: layer))
        }
    }

    func testPlanarPerspectiveZoomFadeAndDepthVelocity() throws {
        let lens = ParticlePerspective(focalLength: 50, z: 0, zScale: 2)
        let layer = CGAffineTransform(translationX: 100, y: 50).scaledBy(x: 2, y: 2)
        let output = CGRect(origin: .zero, size: size)
        let near = try XCTUnwrap(lens.billboard(at: Vector(10, 5, 12.5, 0), velocity: Vector(0, 0, 10, 0),
                                                 transform: layer, output: output))
        XCTAssertEqual(near.placement.tx, 140)
        XCTAssertEqual(near.placement.ty, 70)
        XCTAssertEqual(near.placement.a, 4)
        XCTAssertEqual(near.opacity, 0.5)
        XCTAssertEqual(near.velocity, CGPoint(x: 8, y: 4))
        let child = lens.child(offset: -5, scale: 2)
        let far = try XCTUnwrap(child.billboard(at: Vector(10, 5, -10, 0), velocity: nil,
                                                  transform: layer, output: output))
        XCTAssertEqual(far.placement.tx, 110)
        XCTAssertEqual(far.placement.ty, 55)
        XCTAssertEqual(far.placement.d, 1)
        XCTAssertEqual(far.opacity, 1)
        for z in [25.0, 26, .infinity, .nan] {
            XCTAssertNil(lens.billboard(at: Vector(0, 0, z, 0), velocity: nil, transform: layer, output: output))
        }
    }

    func testOnlyPerspectiveSystemsUseLayerDepthInPlanarScene() throws {
        let emitter: Object = ["name": "boxrandom", "rate": 0, "instantaneous": 1, "origin": "10 0 5"]
        let lens = ParticlePerspective(focalLength: 50, z: 15, zScale: 2)
        for flags in [0, 1, 4, 5] {
            let system = try particles(emitter, flags: flags)
            var canvas = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
            let projected = flags & 4 != 0
            let drawn = try system.draw(system.material.texture.first, time: 0,
                                        transform: .init(translationX: 100, y: 50), blend: .normal, canvas: &canvas,
                                        sink: { source, placement, _, alpha, _ in
                let bounds = source.extent.applying(placement)
                XCTAssertEqual(bounds.midX, projected ? 120 : 110, accuracy: 1e-6)
                XCTAssertEqual(alpha, projected ? 0.5 : 1, accuracy: 1e-6)
            }, perspective: lens)
            XCTAssertTrue(drawn)
        }
    }

    private func particles(_ emitter: Object, trail: Bool = false, flags: Int = 0) throws -> SpriteSystem {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stamp = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try CIContext().writePNGRepresentation(of: stamp, to: folder.appending(path: "dot.png"), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        var spec: Object = ["material": "dot.png", "flags": flags, "emitter": [emitter], "operator": [["name": "movement"]],
                            "initializer": [["name": "sizerandom", "min": 0.2] as Object,
                                            ["name": "velocityrandom", "min": "0 0 -2"] as Object]]
        if trail { spec["renderer"] = [["name": "spritetrail", "length": 4] as Object] }
        let json = folder.appending(path: "particles.json")
        try JSONSerialization.data(withJSONObject: spec).write(to: json)
        let archive = try SceneArchive(manifestURL: json)
        return try SpriteSystem("particles.json", layer: [:], resources: SceneResources(archive), bindings: Bindings([:]))
    }

    private func sprites(_ system: SpriteSystem, at time: Double, z: Double) throws -> [CGRect] {
        var rects = [CGRect]()
        var canvas = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        _ = try system.draw(system.material.texture.first, time: time, transform: .identity, blend: .normal,
                            canvas: &canvas, sink: { source, placement, _, _, _ in
            rects.append(source.extent.applying(placement))
        }, world: camera(z: z))
        return rects
    }

    func testPureDepthMotionStretchesAlongProjectedVelocity() throws {
        let trail = try particles(["name": "boxrandom", "rate": 0, "instantaneous": 1, "origin": "1 0 0"], trail: true)
        let start = try XCTUnwrap(sprites(trail, at: 0, z: 2).first)
        XCTAssertEqual(start.midX, 125, accuracy: 0.001)
        XCTAssertEqual(start.width, 20, accuracy: 0.001)
        XCTAssertEqual(start.height, 5, accuracy: 0.001)
        let later = try XCTUnwrap(sprites(trail, at: 0.5, z: 2).first)
        XCTAssertEqual(later.midX, 150, accuracy: 0.001)
        XCTAssertGreaterThan(later.width, start.width)
        XCTAssertTrue(try sprites(trail, at: 0.5, z: 0.5).isEmpty)
    }

    func testSphereSpansDepthButDiskStaysFlatAndSeekIsStable() throws {
        var spec: Object = ["name": "sphererandom", "rate": 0, "instantaneous": 32, "directions": "1 1 1",
                            "distancemin": 1, "distancemax": 1]
        let system = try particles(spec)
        let first = try sprites(system, at: 0, z: 4)
        XCTAssertEqual(first.count, 32)
        XCTAssertTrue(first.contains { $0.width > 2.5 })
        XCTAssertTrue(first.contains { $0.width < 2.5 })
        _ = try sprites(system, at: 0.3, z: 4)
        XCTAssertEqual(try sprites(system, at: 0, z: 4), first)
        spec["directions"] = "1 1 0"
        let disk = try sprites(particles(spec), at: 0, z: 4)
        XCTAssertEqual(disk.count, 32)
        XCTAssertTrue(disk.allSatisfy { abs($0.width - 2.5) < 0.001 })
    }
}
