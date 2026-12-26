// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class ParticleChildTests: XCTestCase {
    private func system(_ children: [Object], burst: Int = 1, nested: [Object] = [],
                        instance: Object = [:], fade: Object? = nil,
                        points: [Object] = [], childPoints: [Object] = []) throws -> SpriteSystem {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stamp = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try CIContext().writePNGRepresentation(of: stamp, to: folder.appending(path: "sprite.png"), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        func write(_ name: String, count: Int, links: [Object], speed: Int) throws {
            var operators: [Object] = [["name": "movement"]]
            if let fade { operators.append(fade) }
            let spec: Object = [
                "emitter": [["name": "boxrandom", "rate": 0, "instantaneous": count] as Object],
                "initializer": [["name": "velocityrandom", "min": "\(speed) 0 0"] as Object],
                "material": "sprite.png", "operator": operators, "children": links,
                "controlpoint": name == "root.json" ? points : childPoints
            ]
            try JSONSerialization.data(withJSONObject: spec).write(to: folder.appending(path: name))
        }
        try write("root.json", count: burst, links: children, speed: 20)
        try write("child.json", count: 1, links: nested, speed: 0)
        let archive = try SceneArchive(manifestURL: folder.appending(path: "root.json"))
        return try SpriteSystem("root.json", layer: ["instanceoverride": instance], resources: SceneResources(archive),
                                bindings: Bindings([:]))
    }

    private func centers(_ system: SpriteSystem, at time: Double) throws -> [Double] {
        var result = [Double]()
        var target = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        _ = try system.draw(system.material.texture.first, time: time, transform: .init(translationX: 10, y: 10),
                            blend: .normal, canvas: &target, sink: { source, transform, _, _, _ in
            result.append(source.extent.applying(transform).midX)
        })
        return result
    }

    func testFollowCanStartAtANeutralPointButCannotLoseAnOffsetOrOverride() throws {
        let child: Object = ["name": "child.json", "type": "eventfollow", "controlpointstartindex": 1]
        let origin: Object = ["id": 0, "flags": 0, "offset": "0 0 0"]
        let points: [Object] = [origin, ["id": 1, "flags": 0, "offset": "0 0 0"]]
        let graph = try system([child], points: points, childPoints: [origin])
        XCTAssertEqual(try centers(graph, at: 0.5), [20, 20])
        XCTAssertThrowsError(try system([child], points: [origin], childPoints: [origin]))
        XCTAssertThrowsError(try system([child], points: points, childPoints: [["id": 0, "offset": "1 0 0"]]))
        XCTAssertThrowsError(try system([child], instance: ["controlpoint1": "1 0 0"],
                                        points: points, childPoints: [origin]))
        XCTAssertThrowsError(try system([["name": "child.json", "controlpointstartindex": -1]]))
    }

    func testIndependentSpawnFollowAndDeathShareOneBoundedSink() throws {
        let graph = try system([
            ["name": "child.json", "origin": "3 0 0"],
            ["name": "child.json", "type": "eventspawn", "origin": "1 0 0"],
            ["name": "child.json", "type": "eventfollow", "origin": "2 0 0"],
            ["name": "child.json", "type": "eventdeath", "origin": "4 0 0"]
        ])
        XCTAssertEqual(graph.capacity, 5)
        XCTAssertEqual(try centers(graph, at: 0.5), [20, 13, 11, 22])
        XCTAssertEqual(try centers(graph, at: 1.2), [34])
        XCTAssertEqual(try centers(graph, at: 0.5), [20, 13, 11, 22])
    }

    func testIndependentChildUsesLayerEmissionAndEachParticlesOwnAtlasFrame() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Red and blue tiles, each displayed for half a lifetime.
        var file = Data("TEXV0005\0TEXI0001\0".utf8)
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        [0, 4, 2, 1, 2, 1, 0].forEach(append)
        file += Data("TEXB0003\0".utf8)
        [1, UInt32.max, 1, 2, 1, 0, 0, 8].forEach(append)
        file += Data([255, 0, 0, 255, 0, 0, 255, 255])
        file += Data("TEXS0003\0".utf8)
        [2, 1, 1].forEach(append)
        for x in [Float(0), 1] {
            append(0)
            [0.5, x, 0, 1, 0, 0, 1].forEach { append($0.bitPattern) }
        }
        try file.write(to: folder.appending(path: "tiles.tex"))
        let root: Object = [
            "material": "tiles.tex", "children": [["name": "child.json"], ["name": "trail.json"]],
            "emitter": [["name": "boxrandom", "rate": 0]]
        ]
        let child: Object = [
            "material": "tiles.tex", "emitter": [["name": "boxrandom", "rate": 4]],
            "initializer": [["name": "velocityrandom", "min": "10 0 0"]],
            "operator": [["name": "movement"]]
        ]
        let url = folder.appending(path: "root.json")
        try JSONSerialization.data(withJSONObject: root).write(to: url)
        try JSONSerialization.data(withJSONObject: child).write(to: folder.appending(path: "child.json"))
        var trail = child
        trail["renderer"] = [["name": "spritetrail", "length": 0.01]]
        try JSONSerialization.data(withJSONObject: trail).write(to: folder.appending(path: "trail.json"))
        let resources = try SceneResources(SceneArchive(manifestURL: url))
        let graph = try SpriteSystem("root.json", layer: ["instanceoverride": ["count": 0.5, "speed": 2.0]],
                                     resources: resources, bindings: Bindings([:]))
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 32)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        for time in [1.25, 2.25, 1.25] {
            let batch = SpriteBatch(bounds)
            XCTAssertTrue(try graph.draw(graph.material.texture.first, time: time,
                                         transform: .init(translationX: 10, y: 10),
                                         blend: .normal, canvas: &canvas, batch: batch))
            // Two births per second, ages 0.75 and 0.25 at 20 units/sec.
            let centers = batch.instances.map { $0.placement.x + ($0.axes.x + $0.axes.z) * 0.5 }
            XCTAssertEqual(centers, [25, 15, 25, 15])
            XCTAssertEqual(batch.instances.map { $0.tile.x }, [0.5, 0, 0.5, 0])
            XCTAssertEqual(batch.instances.map { $0.axes.z }, [0, 0, 8, 8])
            XCTAssertEqual(batch.runs.map(\.immutable), [true])
            XCTAssertNil(batch.immutableSource)
        }
    }

    func testChildInstanceLimitAndProbability() throws {
        let graph = try system([["name": "child.json", "type": "eventfollow", "maxcount": 2]], burst: 6)
        XCTAssertEqual(graph.capacity, 8)
        XCTAssertEqual(try centers(graph, at: 0.5).count, 8)
        let disabled = try system([["name": "child.json", "type": "eventspawn", "probability": 0]])
        XCTAssertEqual(try centers(disabled, at: 0.5).count, 1)
    }

    private func appearance(_ system: SpriteSystem, at time: Double) throws -> [Vector] {
        var result = [Vector]()
        var target = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        _ = try system.draw(system.material.texture.first, time: time, transform: .init(translationX: 10, y: 10),
                            blend: .normal, canvas: &target, sink: { source, transform, color, alpha, _ in
            result.append(Vector(source.extent.applying(transform).width, color.x, color.y, alpha))
        })
        return result
    }

    func testChildSystemsShareInstanceOpacitySizeAndTintOnce() throws {
        let children: [Object] = [["name": "child.json"], ["name": "child.json", "type": "eventspawn"]]
        let graph = try system(children, instance: ["size": 0.5, "alpha": 0.15, "colorn": "1 0.5 1"])
        let child = Vector(4, 1, 0.25, 0.15)
        XCTAssertEqual(try appearance(graph, at: 0.25), [Vector(4, 1, 0.5, 0.15), child, child])
        for instance in [["size": 0], ["alpha": 0]] {
            XCTAssertTrue(try appearance(system(children, instance: instance), at: 0.25).isEmpty)
        }
        let disabled = try system(children, instance: ["enabled": false, "alpha": 0])
        XCTAssertEqual(try appearance(disabled, at: 0.25), Array(repeating: Vector(8, 1, 1, 1), count: 3))
    }

    func testDeathEventUsesSceneTimeForInheritedAlphaAndParticleAgeForFade() throws {
        let keys: [Object] = [["frame": 0, "value": "0", "interpolation": "linear"],
                              ["frame": 20, "value": "1", "interpolation": "linear"]]
        let track: Object = ["value": "0", "animation": ["fps": 10, "frames": 20, "keyframes": keys]]
        let graph = try system([["name": "child.json", "type": "eventdeath"]],
                               instance: ["alpha": track], fade: ["name": "alphafade"])
        // The child starts at one second. Its two default ramps meet halfway through its own lifetime.
        for time in [1.25, 1.5, 1.75, 1.25] {
            let fade = time == 1.5 ? 1.0 : 0.5
            let alpha = try XCTUnwrap(appearance(graph, at: time).first?.w)
            XCTAssertEqual(alpha, time / 2 * fade, accuracy: 1e-6)
        }
    }

    func testCycleAndUnboundedChildListsAreRefused() throws {
        XCTAssertThrowsError(try system([["name": "child.json"]], nested: [["name": "ROOT.JSON"]]))
        XCTAssertThrowsError(try system(Array(repeating: ["name": "child.json"], count: 9)))
        XCTAssertThrowsError(try system([["name": "child.json", "type": "eventunknown"]]))
        XCTAssertThrowsError(try system([["name": "child.json", "maxcount": -1]]))
    }
}
