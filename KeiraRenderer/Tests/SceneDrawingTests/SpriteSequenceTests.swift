// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SpriteSequenceTests: XCTestCase {
    private let pixel = CGRect(x: 0, y: 0, width: 1, height: 1)

    private func frames(duration: Double = 1, orientation: CGImagePropertyOrientation = .up) -> [Texture.Frame] {
        let right = pixel.offsetBy(dx: 1, dy: 0)
        let page = CIImage(color: .white).cropped(to: right)
            .composited(over: CIImage(color: .black).cropped(to: pixel.union(right)))
        return [.init(end: duration / 4, source: page, bounds: pixel, orientation: .up, displaySize: pixel.size),
                .init(end: duration, source: page, bounds: right, orientation: orientation, displaySize: pixel.size)]
    }

    func testRefractedAtlasFramesModulateTheBackdropBeforeBlending() throws {
        let pass = try SpritePass()
        let source = frames()
        let sequence = try XCTUnwrap(SpriteSequence(source, spec: [:], bindings: Bindings([:])))
        let extent = CGRect(x: 0, y: 0, width: 4, height: 1)
        let canvas = CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)).cropped(to: extent)
        let batch = pass.batch(extent, over: canvas, normalMap: nil, refraction: 0, budget: ParticleFrameBudget())
        let sheet = SpriteSequence.Draw(sequence: sequence, batch: batch, tint: .white, opacity: 1)
        for i in 0..<4 {
            try sheet.append(source[0].image, CGAffineTransform(translationX: CGFloat(i), y: 0), .white, 1,
                             i < 2 ? .normal : .filter("CIAdditionCompositing"),
                             progress: i.isMultiple(of: 2) ? 0 : 0.25, seed: 0)
        }
        let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: 0)
        var pixels = [UInt8](repeating: 0, count: 16)
        CIContext().render(image, toBitmap: &pixels, rowBytes: 16, bounds: extent, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        for (i, expected) in [0, 102, 102, 204].enumerated() {
            XCTAssertEqual(Int(pixels[i * 4]), expected, accuracy: 1)
        }
    }

    func testRefractionUsesPackedNormalMaskAndSpriteOpacity() throws {
        let pass = try SpritePass()
        let extent = CGRect(x: 0, y: 0, width: 16, height: 1)
        let source = CIImage(color: .white).cropped(to: extent)
        let canvas = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 1))
            .composited(over: source)
        func row(mask: CGFloat, opacity: Double) throws -> [Int] {
            // Packed AG = (0.75, 0.5) gives a half-strength rightward displacement.
            let map = CIImage(color: CIColor(red: mask, green: 0.5, blue: 0, alpha: 0.75)).cropped(to: pixel)
            let batch = pass.batch(extent, over: canvas, normalMap: map, refraction: 0.5, budget: ParticleFrameBudget())
            try batch.append(source, .identity, .white, opacity, .normal)
            let image = try pass.draw(batch, over: canvas, normalMap: map, refraction: 0.5)
            var pixels = [UInt8](repeating: 0, count: 64)
            CIContext().render(image, toBitmap: &pixels, rowBytes: 64, bounds: extent, format: .RGBA8,
                               colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return (0..<16).map { Int(pixels[$0 * 4]) }
        }
        XCTAssertEqual(try row(mask: 1, opacity: 1).firstIndex(of: 255), 4)
        XCTAssertEqual(try row(mask: 0, opacity: 1).firstIndex(of: 255), 8)
        let half = try row(mask: 1, opacity: 0.5)
        XCTAssertEqual(half[5], 0)
        XCTAssertEqual(half[6], 128, accuracy: 1)
    }

    func testMinificationPreservesThinHighlightsAndIsolatesAtlasCells() throws {
        let pass = try SpritePass()
        let canvas = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 2, height: 1))
        // Bilinear sampling at the center misses this line entirely. The
        // adjacent atlas tile must remain black regardless of minification.
        let extent = CGRect(x: 0, y: 0, width: 32, height: 32)
        let texture = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 32))
            .composited(over: CIImage(color: .black).cropped(to: extent))
        for _ in 0..<2 {
            let batch = pass.batch(canvas.extent, over: canvas, normalMap: nil, refraction: nil,
                                   budget: ParticleFrameBudget())
            batch.immutableSource = texture
            let scale = CGAffineTransform(scaleX: 1.0 / 32, y: 1.0 / 32)
            try batch.append(texture, scale, .white, 1, .normal)
            try batch.appendTile(texture, scale.translatedBy(x: 32, y: 0), .white, 1, .normal,
                                 page: texture, tile: SIMD4(0.5, 0, 1, 1))
            let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
            var pixels = [UInt8](repeating: 0, count: 8)
            CIContext().render(image, toBitmap: &pixels, rowBytes: 8, bounds: canvas.extent, format: .RGBA8,
                               colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            XCTAssertEqual(Int(pixels[0]), 32, accuracy: 1)
            XCTAssertEqual(pixels[4], 0)
        }
    }

    func testMinifiedAnimatedTilesKeepSmallHighlightsWithoutNeighbourBleed() throws {
        let pass = try SpritePass()
        let canvas = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 3, height: 1))
        let cell = CGRect(x: 0, y: 0, width: 16, height: 16)
        let first = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 16))
        let page = first.composited(over: CIImage(color: .white).cropped(to: cell.offsetBy(dx: 32, dy: 0)))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 16)))
        let frames = [cell, cell.offsetBy(dx: 16, dy: 0)].enumerated().map { i, bounds in
            Texture.Frame(end: Double(i + 1), source: page, bounds: bounds, orientation: .up, displaySize: cell.size)
        }
        let sequence = try XCTUnwrap(SpriteSequence(frames, spec: [:], bindings: Bindings([:])))
        let batch = pass.batch(canvas.extent, over: canvas, normalMap: nil, refraction: nil, budget: ParticleFrameBudget())
        batch.immutableSource = page
        let sheet = SpriteSequence.Draw(sequence: sequence, batch: batch, tint: .white, opacity: 1)
        for (i, progress) in [0.0, 0.25, 0.5].enumerated() {
            let transform = CGAffineTransform(translationX: CGFloat(i), y: 0).scaledBy(x: 1.0 / 16, y: 1.0 / 16)
            try sheet.append(frames[0].image, transform, .white, 1, .normal, progress: progress, seed: 0)
        }
        let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
        var pixels = [UInt8](repeating: 0, count: 12)
        CIContext().render(image, toBitmap: &pixels, rowBytes: 12, bounds: canvas.extent, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        // A direct center sample misses the narrow stripe. Going past the
        // last aligned mip would also mix the black tile with white art.
        XCTAssertEqual(Int(pixels[0]), 64, accuracy: 1)
        XCTAssertEqual(Int(pixels[4]), 32, accuracy: 1)
        XCTAssertEqual(pixels[8], 0)
    }

    func testMinifiedAdditiveSpriteRetainsItsBrightCenter() throws {
        let pass = try SpritePass()
        let view = CGRect(x: 0, y: 0, width: 10, height: 5)
        let canvas = CIImage(color: .black).cropped(to: view)
        let extent = CGRect(x: 0, y: 0, width: 32, height: 32)
        let texture = CIImage(color: .white).cropped(to: extent.insetBy(dx: 12, dy: 12))
            .composited(over: CIImage(color: .clear).cropped(to: extent))
        let batch = pass.batch(view, over: canvas, normalMap: nil, refraction: nil, budget: ParticleFrameBudget())
        batch.immutableSource = texture
        let scale = CGAffineTransform(translationX: 0.5, y: 0.5).scaledBy(x: 0.125, y: 0.125)
        try batch.append(texture, scale, .white, 1, .normal)
        try batch.append(texture, scale.translatedBy(x: 40, y: 0), .white, 1, .filter("CIAdditionCompositing"))
        let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
        var pixels = [UInt8](repeating: 0, count: 200)
        CIContext().render(image, toBitmap: &pixels, rowBytes: 40, bounds: view, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertEqual(Int(pixels[(20 + 2) * 4]), 64, accuracy: 1)
        XCTAssertEqual(Int(pixels[(20 + 7) * 4]), 255, accuracy: 1)
        XCTAssertEqual(pixels[(20 + 8) * 4], 0)
    }

    func testLifetimeAndTimedSequencesKeepFrameDelaysAndLoop() throws {
        let bindings = try Bindings([:])
        let life = try XCTUnwrap(SpriteSequence(frames(), spec: [:], bindings: bindings))
        XCTAssertEqual(life.tile(progress: 0.24, seed: 0).x, 0)
        XCTAssertEqual(life.tile(progress: 0.25, seed: 0).x, 0.5)
        let timed = try XCTUnwrap(SpriteSequence(frames(duration: 4), spec: ["sequencemultiplier": 2],
                                                  bindings: bindings))
        XCTAssertEqual(timed.tile(progress: 0.12, seed: 1).x, 0)
        XCTAssertEqual(timed.tile(progress: 0.125, seed: 1).x, 0.5)
        XCTAssertEqual(timed.tile(progress: 0.5, seed: 1).x, 0)
        XCTAssertNil(try SpriteSequence(frames(orientation: .down), spec: [:], bindings: bindings))
    }

    func testRandomFrameIsStableForOneParticleAcrossSeeks() throws {
        let sequence = try XCTUnwrap(SpriteSequence(frames(), spec: ["animationmode": "randomframe"],
                                                     bindings: Bindings([:])))
        let seeds = UInt64(0)..<64
        let early = seeds.map { sequence.tile(progress: 0, seed: $0).x }
        XCTAssertEqual(Set(early), [0, 0.5])
        XCTAssertEqual(early, seeds.map { sequence.tile(progress: 0.8, seed: $0).x })
    }

    func testTimedAtlasBlendsWithinOneDrawAndCanHoldDiscreteFrames() throws {
        let frames = frames()
        let pass = try SpritePass()
        let view = CGRect(x: 0, y: 0, width: 4, height: 1)
        let canvas = CIImage(color: .blue).cropped(to: view)
        let bindings = try Bindings([:])
        let batch = pass.batch(view, over: canvas, normalMap: nil, refraction: nil, budget: ParticleFrameBudget())
        batch.immutableSource = frames[0].source
        func draw(_ spec: Object, _ progress: Double, _ x: CGFloat) throws {
            let sequence = try XCTUnwrap(SpriteSequence(frames, spec: spec, bindings: bindings, coverage: true))
            let sheet = SpriteSequence.Draw(sequence: sequence, batch: batch, tint: .white, opacity: 1)
            try sheet.append(frames[0].image, CGAffineTransform(translationX: x, y: 0), .white, 1,
                             .normal, progress: progress, seed: 0)
        }
        // The first cell lasts one quarter of the normalized timeline.
        try draw([:], 0.125, 0)
        try draw(["noframeblending": true], 0.125, 1)
        try draw(["sequencemultiplier": 2], 0.3125, 2)
        try draw(["sequencemultiplier": 2], 0.8125, 3)
        XCTAssertEqual(batch.runs.count, 1)
        let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
        var pixels = [UInt8](repeating: 0, count: 16)
        CIContext().render(image, toBitmap: &pixels, rowBytes: 16, bounds: view, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        for (i, expected) in [128, 0, 128, 255].enumerated() {
            XCTAssertEqual(Int(pixels[i * 4]), expected, accuracy: 1)
            XCTAssertEqual(pixels[i * 4 + 2], 255)
        }
    }

    func testConsecutiveSpriteLayersRespectImageAndBlendOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = CIContext()
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        for (name, color) in [("red", CIColor.red), ("blue", .blue), ("green", .green)] {
            let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
            try context.writePNGRepresentation(of: image, to: folder.appending(path: name + ".png"),
                                               format: .RGBA8, colorSpace: space)
            let system: Object = [
                "material": name + ".png", "maxcount": 12,
                "emitter": [["name": "boxrandom", "instantaneous": 12, "rate": 0]],
                "initializer": [["name": "lifetimerandom", "min": 2], ["name": "sizerandom", "min": 12]]
            ]
            try JSONSerialization.data(withJSONObject: system).write(to: folder.appending(path: name + ".json"))
        }
        let layers: [Object] = [
            ["particle": "red.json", "origin": "16 16 0"],
            ["particle": "blue.json", "origin": "16 16 0", "blending": "additive"],
            ["image": "green.png", "origin": "16 16 0", "size": "4 4"],
            ["particle": "blue.json", "origin": "48 16 0"],
            ["particle": "red.json", "origin": "48 16 0"]
        ]
        let raw: Object = ["general": ["orthogonalprojection": ["width": 64, "height": 32]], "objects": layers]
        let url = folder.appending(path: "scene.json")
        try JSONSerialization.data(withJSONObject: raw).write(to: url)
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: url), instancedParticles: true)
        for time in [0.1, 0.3] {
            let frame = try scene.frame(at: time, size: CGSize(width: 64, height: 32), pointer: nil)
            for (x, expected) in [(12, [255, 0, 255, 255]), (16, [0, 255, 0, 255]), (48, [255, 0, 0, 255])] {
                var rgba = [UInt8](repeating: 0, count: 4)
                context.render(frame, toBitmap: &rgba, rowBytes: 4, bounds: pixel.offsetBy(dx: CGFloat(x), dy: 16),
                               format: .RGBA8, colorSpace: space)
                XCTAssertEqual(rgba.map(Int.init), expected)
            }
        }
    }

    func testDirectSpriteAttachmentRequiresExclusiveCanvasAndNoRefraction() throws {
        let stream = try SceneCommands()
        let pass = try SpritePass(stream: stream)
        let sprite = CIImage(color: .white).cropped(to: pixel)
        let background = CIImage(color: .black).cropped(to: pixel)
        func draw(_ input: CIImage, strength: Double? = nil) throws -> CIImage {
            let batch = pass.batch(pixel, over: input, normalMap: nil, refraction: strength, budget: ParticleFrameBudget())
            try batch.append(sprite, .identity, .white, 0.5, .normal)
            return try pass.draw(batch, over: input, normalMap: nil, refraction: strength)
        }
        try stream.frame {
            let first = try draw(background)
            let texture = try XCTUnwrap(stream.texture(for: first))
            let second = try draw(first)
            XCTAssertNil(stream.texture(for: first))
            XCTAssertTrue(stream.texture(for: second) === texture)
            let refracted = try draw(second, strength: 0.5)
            XCTAssertFalse(try XCTUnwrap(stream.texture(for: refracted)) === texture)
        }
    }

    func testDecodedSpriteMipKeepsLogicalGeometryAndRejectsModifiedArt() throws {
        let box = CGRect(x: 0, y: 0, width: 64, height: 32)
        let batch = SpriteBatch(box)
        let logical = CIImage(color: .white).cropped(to: box)
        let mip = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 8))
        batch.immutableSource = logical
        batch.decodedSource = mip
        try batch.append(logical, .identity, .white, 1, .normal)
        let modified = logical.tint(.white, alpha: 0.5)
        try batch.append(modified, .identity, .white, 1, .normal)
        XCTAssertEqual(batch.instances.first?.axes, SIMD4<Float>(64, 0, 0, 32))
        XCTAssertTrue(batch.runs.first?.source === mip)
        XCTAssertTrue(batch.runs.first?.immutable == true)
        XCTAssertTrue(batch.runs.last?.source === modified)
        XCTAssertTrue(batch.runs.last?.immutable == false)
    }

    func testCompactSpriteUploadsRequirePremultipliedSDRArtwork() throws {
        let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let provider = try XCTUnwrap(CGDataProvider(data: Data([96, 48, 8, 128, 32, 16, 4, 64]) as CFData))
        func image(_ space: CGColorSpace, _ alpha: CGImageAlphaInfo) throws -> CIImage {
            let base = try XCTUnwrap(CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: 8, space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent))
            return CIImage(cgImage: base)
        }
        let source = try image(sRGB, .premultipliedLast)
        XCTAssertEqual(SpritePass.uploadFormat(source), .rgba8Unorm)
        XCTAssertEqual(SpritePass.uploadFormat(try image(p3, .premultipliedLast)), .rgba16Float)
        XCTAssertEqual(SpritePass.uploadFormat(try image(sRGB, .last)), .rgba16Float)
        XCTAssertEqual(SpritePass.uploadFormat(source.tint(.white, alpha: 0.5)), .rgba16Float)

        let pass = try SpritePass()
        let view = CGRect(x: 0, y: 0, width: 12, height: 3)
        let background = CIImage(color: .blue).cropped(to: view)
        let context = CIContext()
        func pixels(immutable: Bool) throws -> [UInt8] {
            let batch = pass.batch(view, over: background, normalMap: nil, refraction: nil, budget: ParticleFrameBudget())
            if immutable { batch.immutableSource = source }
            try batch.append(source, CGAffineTransform(scaleX: 6, y: 3), .white, 1, .normal)
            let image = try pass.draw(batch, over: background, normalMap: nil, refraction: nil)
            var bytes = [UInt8](repeating: 0, count: 12 * 3 * 4)
            context.render(image, toBitmap: &bytes, rowBytes: 48, bounds: view, format: .RGBA8, colorSpace: sRGB)
            return bytes
        }
        let reference = try pixels(immutable: false)
        XCTAssertEqual(pass.cachedBytes, 0)
        let compact = try pixels(immutable: true)
        XCTAssertGreaterThan(pass.cachedBytes, 0)
        for (a, b) in zip(reference, compact) { XCTAssertLessThanOrEqual(abs(Int(a) - Int(b)), 1) }
        XCTAssertEqual(try pixels(immutable: true), compact)
    }

    func testMaskTilesShareDrawAndUploadWithoutNeighborBleed() throws {
        let frames = frames()
        let sequence = try XCTUnwrap(SpriteSequence(frames, spec: [:], bindings: Bindings([:]), coverage: true))
        let pass = try SpritePass()
        let view = CGRect(x: 0, y: 0, width: 8, height: 1)
        let canvas = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: view)
        let context = CIContext()
        var bytes = 0
        for cycle in 0..<2 {
            let batch = pass.batch(view, over: canvas, normalMap: nil, refraction: nil, budget: ParticleFrameBudget())
            batch.immutableSource = sequence.page
            let sheet = SpriteSequence.Draw(sequence: sequence, batch: batch, tint: .white, opacity: 1)
            for i in 0..<2 {
                let transform = CGAffineTransform(translationX: CGFloat(4 * i), y: 0).scaledBy(x: 4, y: 1)
                try sheet.append(frames[0].image, transform, .white, 1, .normal, progress: Double(i) / 2, seed: 0)
            }
            XCTAssertEqual(batch.runs.count, 1)
            let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
            var pixels = [UInt8](repeating: 0, count: 32)
            context.render(image, toBitmap: &pixels, rowBytes: 32, bounds: view, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            for i in 0..<8 {
                XCTAssertEqual(Array(pixels[(i * 4)..<(i * 4 + 4)]),
                               i < 4 ? [0, 0, 255, 255] : [255, 255, 255, 255])
            }
            if cycle == 0 { bytes = pass.cachedBytes }
            XCTAssertGreaterThan(bytes, 0)
            XCTAssertEqual(bytes, pass.cachedBytes)
        }
    }
}
