// SPDX-License-Identifier: MIT
import CoreImage
import Metal
import XCTest
@testable import KeiraSceneProvider

final class MetalPresentationTests: XCTestCase {
    func testNativeAndLanczosOutputsMatchCoreImageIncludingEdgesAndAlpha() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple4),
              let queue = device.makeCommandQueue() else { throw XCTSkip("Requires Apple GPU") }
        let presenter = try XCTUnwrap(MetalPresentation(device: device))
        let working = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: working])
        func texture(_ width: Int, _ height: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
            let spec = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            spec.usage = [.shaderRead, .shaderWrite, .renderTarget]
            spec.storageMode = .shared
            return try XCTUnwrap(device.makeTexture(descriptor: spec))
        }
        func bytes(_ texture: MTLTexture) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(&pixels, bytesPerRow: texture.width * 4,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            return pixels
        }
        let input = try texture(65, 39, .rgba16Float)
        let highlight = try XCTUnwrap(CIColor(red: 1.6, green: 0.18, blue: 0.04, alpha: 1, colorSpace: working))
        let source = CIImage(color: highlight).cropped(to: CGRect(x: 0, y: 15, width: 29, height: 24))
            .composited(over: CIImage(color: CIColor(red: 0.1, green: 0.3, blue: 1, alpha: 0.5)))
        let upload = try XCTUnwrap(queue.makeCommandBuffer())
        context.render(source, to: input, commandBuffer: upload,
                       bounds: CGRect(x: 0, y: 0, width: 65, height: 39), colorSpace: working)
        upload.commit()
        upload.waitUntilCompleted()
        XCTAssertEqual(upload.status, .completed)
        let image = try XCTUnwrap(CIImage(mtlTexture: input, options: [.colorSpace: working]))
        // Cross the exact 2x boundary on each axis, then reuse the same
        // presenter at 2x to catch stale coefficient tables and grid sizes.
        for (width, height) in [(65, 39), (130, 78), (130, 77), (129, 78), (101, 61), (260, 156),
                                (195, 117), (213, 125), (260, 155), (194, 156), (163, 98), (130, 79), (130, 78)] {
            let expected = try texture(width, height, .bgra8Unorm)
            let actual = try texture(width, height, .bgra8Unorm)
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let sx = bounds.width / image.extent.width, sy = bounds.height / image.extent.height
            let scaled = sx == 1 ? image : image.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
            let reference = scaled.composited(over: CIImage(color: .black)).cropped(to: bounds)
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            context.render(reference.oriented(.downMirrored), to: expected, commandBuffer: buffer,
                           bounds: bounds, colorSpace: color)
            XCTAssertTrue(presenter.encode(input: input, output: actual, buffer: buffer))
            buffer.commit()
            buffer.waitUntilCompleted()
            XCTAssertEqual(buffer.status, .completed)
            let error = zip(bytes(expected), bytes(actual)).map { abs(Int($0) - Int($1)) }
            if sx == 2 && sy == 2 {
                XCTAssertLessThanOrEqual(error.max() ?? .max, 2)
                XCTAssertLessThanOrEqual(error.filter { $0 > 1 }.count, error.count / 100)
            } else {
                XCTAssertLessThanOrEqual(error.max() ?? .max, sx == 1 ? 1 : 3)
            }
            XCTAssertLessThan(Double(error.reduce(0, +)) / Double(error.count), 0.5)
        }
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        XCTAssertFalse(presenter.encode(input: input, output: input, buffer: buffer))
        XCTAssertFalse(presenter.encode(input: input, output: try texture(16, 8, .bgra8Unorm), buffer: buffer))
        XCTAssertEqual(buffer.status, .notEnqueued)
    }

    func testFramingAndPresentationEditsRequireTheFullImageGraph() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = folder.appendingPathComponent("project.json")
        try Data(#"{"type":"scene","file":"scene.json"}"#.utf8).write(to: project)
        let scene = #"{"objects":[{"image":"white.png","size":"16 16"}],"general":{"orthogonalprojection":{"width":16,"height":16}}}"#
        try Data(scene.utf8).write(to: folder.appendingPathComponent("scene.json"))
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        try CIContext().writePNGRepresentation(of: white, to: folder.appendingPathComponent("white.png"),
                                               format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let env = ["SCENE_GUI_PROJECT": project.path, "KEIRA_SCENE_METALFX": "1", "KEIRA_SCENE_METALFX_SCALE": "0.5"]
        let config = try Launch(env)
        let frames = try SceneFrames(config: config)
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 480)
        func current() throws -> SceneFrames.Frame {
            try frames.frame(at: 0, bounds: bounds, scale: 0.5, pointer: nil, spectrum: [], consumingQueue: nil)
        }
        XCTAssertTrue(frames.canPresentDirectly(try current(), bounds: bounds))
        for change in [
            ["KEIRA_SCENE_OUTPUT_SCALING": "1"], ["KEIRA_SCENE_PRESENTATION_FLIP_X": "1"],
            ["KEIRA_SCENE_PRESENTATION_FREE": "1", "KEIRA_SCENE_PRESENTATION_ZOOM": "2"],
            ["KEIRA_SCENE_PRESENTATION_FREE": "1", "KEIRA_SCENE_PRESENTATION_Y": "0.1"],
            ["KEIRA_SCENE_PRESENTATION_TINT_STRENGTH": "0.5"], ["KEIRA_SCENE_PRESENTATION_BRIGHTNESS": "0.2"]
        ] {
            frames.configure(try Launch(env.merging(change) { _, next in next }))
            let frame = try current()
            XCTAssertFalse(frames.canPresentDirectly(frame, bounds: bounds), "\(change)")
            XCTAssertEqual(try frames.image(for: frame, bounds: bounds).extent, bounds)
        }
        frames.configure(config)
        XCTAssertTrue(frames.canPresentDirectly(try current(), bounds: bounds))
    }
}
