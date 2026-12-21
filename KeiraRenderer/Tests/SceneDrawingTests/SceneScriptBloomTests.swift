// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneScriptBloomTests: XCTestCase {
    func testAudioTracksKeepBothBloomModesLiveAndSeparate() throws {
        let audio = """
            let samples = engine.registerAudioBuffers(16);
            export function update(value) {
                return samples.average[0];
            }
            """
        let script: Object = ["script": audio, "value": 0.9]
        for hdr in [true, false] {
            let general: Object = [
                "bloom": true, "bloomhdr": hdr,
                "bloomstrength": hdr ? script as Any : 2, "bloomthreshold": hdr ? script as Any : 0.3,
                "bloomhdrstrength": hdr ? 3 : script as Any, "bloomhdrthreshold": hdr ? 0.7 : script as Any
            ]
            let scene: Object = ["general": general]
            let bindings = try Bindings([:], sceneScriptEnabled: true)
            let bloom = try SceneBloom(general, bindings: bindings)
            try bindings.validateScripts(in: scene)
            XCTAssertTrue(bindings.usesSpectrum)
            XCTAssertFalse(bloom.isStatic)
            let size = CGSize(width: 8, height: 8)
            try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil,
                                    spectrum: [Float](repeating: 0.5, count: 128))
            XCTAssertEqual(bloom.intensity.at(0).x, hdr ? 3 : 2)
            XCTAssertEqual(bloom.threshold.at(0).x, hdr ? 0.7 : 0.3)
            XCTAssertEqual((hdr ? bloom.standardStrength : bloom.hdrStrength).at(0).x, 0.5)
            XCTAssertEqual((hdr ? bloom.standardThreshold : bloom.hdrThreshold).at(0).x, 0.5)
            XCTAssertThrowsError(try SceneBloom(general, bindings: Bindings([:])))
        }
    }

    func testScenePropertiesCanWriteBothBloomModesIndependently() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: bounds)
        try context.writePNGRepresentation(of: gray, to: dir.appendingPathComponent("gray.png"),
                                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let source = """
            export function update(value) {
                thisScene.bloomstrength = engine.runtime;
                thisScene.bloomthreshold = 0;
                thisScene.bloomhdrstrength = 0;
                thisScene.bloomhdrthreshold = 1;
                thisScene.bloomtint = new Vec3(thisScene.bloomhdrthreshold, thisScene.bloomhdrstrength, 0);
                return value;
            }
            """
        let layer: Object = ["image": "gray.png", "alpha": ["value": 1, "script": source]]
        let general: Object = ["bloom": true, "bloomhdr": false, "bloomstrength": 0, "bloomthreshold": 1,
                               "orthogonalprojection": ["width": 64, "height": 64]]
        let url = dir.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: ["general": general, "objects": [layer]]).write(to: url)
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: url), sceneScriptEnabled: true)
        func sample(_ time: Double) throws -> [UInt8] {
            let frame = try scene.frame(at: time, size: bounds.size, pointer: nil)
            var rgba = [UInt8](repeating: 0, count: 4)
            context.render(frame, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: 32, y: 32, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return rgba
        }
        let dim = try sample(0), bright = try sample(1)
        XCTAssertGreaterThan(Int(bright[0]), Int(dim[0]) + 20)
        XCTAssertEqual(Array(bright.dropFirst()), Array(dim.dropFirst()))
    }

    func testOnlyUnusedUnscriptedValuesCanBeMalformed() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let malformed: Object = ["bloomhdrstrength": "legacy"]
        XCTAssertNoThrow(try SceneBloom(malformed, bindings: bindings))
        XCTAssertThrowsError(try SceneBloom(["bloomhdr": true, "bloomhdrstrength": "legacy"], bindings: bindings))
        let bad: Object = ["script": "export function update( {", "value": 1]
        XCTAssertThrowsError(try SceneBloom(["bloomhdrthreshold": bad], bindings: bindings))
    }
}
