// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class ParticleChildTests: XCTestCase {
    private func system(_ children: [Object], burst: Int = 1, nested: [Object] = []) throws -> SpriteSystem {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stamp = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try CIContext().writePNGRepresentation(of: stamp, to: folder.appending(path: "sprite.png"), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        func write(_ name: String, count: Int, links: [Object], speed: Int) throws {
            let spec: Object = [
                "emitter": [["name": "boxrandom", "rate": 0, "instantaneous": count] as Object],
                "initializer": [["name": "velocityrandom", "min": "\(speed) 0 0"] as Object],
                "material": "sprite.png", "operator": [["name": "movement"]], "children": links
            ]
            try JSONSerialization.data(withJSONObject: spec).write(to: folder.appending(path: name))
        }
        try write("root.json", count: burst, links: children, speed: 20)
        try write("child.json", count: 1, links: nested, speed: 0)
        let archive = try SceneArchive(manifestURL: folder.appending(path: "root.json"))
        return try SpriteSystem("root.json", layer: [:], resources: SceneResources(archive), bindings: Bindings([:]))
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

    func testChildInstanceLimitAndProbability() throws {
        let graph = try system([["name": "child.json", "type": "eventfollow", "maxcount": 2]], burst: 6)
        XCTAssertEqual(graph.capacity, 8)
        XCTAssertEqual(try centers(graph, at: 0.5).count, 8)
        let disabled = try system([["name": "child.json", "type": "eventspawn", "probability": 0]])
        XCTAssertEqual(try centers(disabled, at: 0.5).count, 1)
    }

    func testCycleAndUnboundedChildListsAreRefused() throws {
        XCTAssertThrowsError(try system([["name": "child.json"]], nested: [["name": "ROOT.JSON"]]))
        XCTAssertThrowsError(try system(Array(repeating: ["name": "child.json"], count: 9)))
        XCTAssertThrowsError(try system([["name": "child.json", "type": "eventunknown"]]))
        XCTAssertThrowsError(try system([["name": "child.json", "maxcount": -1]]))
    }
}
