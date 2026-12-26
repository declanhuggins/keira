// SPDX-License-Identifier: MIT
import CoreImage
import Metal
import simd
import XCTest
@testable import SceneDrawing

final class MeshColorTransferTests: XCTestCase {
    private func commands() throws -> MTLCommandQueue {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple4),
              device.readWriteTextureSupport == .tier2,
              let queue = device.makeCommandQueue() else { throw XCTSkip("Requires Apple GPU with read-write textures") }
        return queue
    }

    private func texture(_ queue: MTLCommandQueue, _ w: Int, _ h: Int) throws -> MTLTexture {
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h,
                                                           mipmapped: false)
        spec.usage = [.shaderRead, .shaderWrite, .renderTarget]
        spec.storageMode = .shared
        return try XCTUnwrap(queue.device.makeTexture(descriptor: spec))
    }

    private func source(_ queue: MTLCommandQueue) throws -> MTLTexture {
        let result = try texture(queue, 8, 5)
        var pixels = [Float16]()
        for i in 0..<40 {
            let alpha = Float16(i / 8 + 1) / 5
            let rgb: [Float16] = i.isMultiple(of: 2) ? [1.3, -0.2, 0.003] : [0, 1, 0.65]
            pixels.append(contentsOf: rgb.map { $0 * alpha })
            pixels.append(alpha)
        }
        result.replace(region: MTLRegionMake2D(0, 0, 8, 5), mipmapLevel: 0, withBytes: &pixels, bytesPerRow: 64)
        return result
    }

    func testLinearTransferMatchesCoreImageBeforeAndAfterScaling() throws {
        let queue = try commands()
        let transfer = try XCTUnwrap(MeshColorTransfer(device: queue.device))
        let input = try source(queue)
        let display = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let linear = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let image = try XCTUnwrap(CIImage(mtlTexture: input, options: [.colorSpace: display]))
        let context = CIContext(mtlCommandQueue: queue)
        func read(_ texture: MTLTexture) -> [Float16] {
            var values = [Float16](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(&values, bytesPerRow: 8 * texture.width,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            return values
        }
        for scale in [1.0, 0.625] {
            let scaled = image.transformed(by: .init(scaleX: scale, y: scale))
            let area = scaled.extent.integral
            let expected = try texture(queue, Int(area.width), Int(area.height))
            let actual = try texture(queue, Int(area.width), Int(area.height))
            let start = try XCTUnwrap(queue.makeCommandBuffer())
            XCTAssertFalse(transfer.linearize(input, to: actual, scale: 0.25, in: start))
            XCTAssertFalse(transfer.linearize(input, to: input, scale: 1, in: start))
            context.render(scaled, to: expected, commandBuffer: start, bounds: area, colorSpace: linear)
            XCTAssertTrue(transfer.linearize(input, to: actual, scale: scale, in: start))
            start.commit()
            start.waitUntilCompleted()
            XCTAssertEqual(start.status, .completed)
            for (a, b) in zip(read(expected), read(actual)) { XCTAssertEqual(Double(a), Double(b), accuracy: 0.005) }
            let end = try XCTUnwrap(queue.makeCommandBuffer())
            context.render(scaled, to: expected, commandBuffer: end, bounds: area, colorSpace: display)
            XCTAssertTrue(transfer.display(actual, in: end))
            end.commit()
            end.waitUntilCompleted()
            XCTAssertEqual(end.status, .completed)
            for (a, b) in zip(read(expected), read(actual)) { XCTAssertEqual(Double(a), Double(b), accuracy: 0.003) }
        }
    }

    func testOrderedReflectiveMeshReturnsAnEncodedCanvasAttachment() throws {
        try requireMeshOutput()
        let queue = try commands()
        let stream = try SceneCommands(queue: queue)
        let display = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let surface = try source(queue)
        let image = try XCTUnwrap(CIImage(mtlTexture: surface, options: [.colorSpace: display]))
        let size = image.extent.size
        let plane = try SceneMesh.plane(size: size, anchor: .zero)
        let pass = try MeshPass(meshes: [plane], stream: stream)
        let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: false, color: image,
                            normals: nil, emissive: nil, lighting: false, roughness: 0.4, metalness: 0,
                            emission: 0, reflection: 0.7, castsShadow: false,
                            posedVertices: plane.vertices, surfaceTexture: surface)
        let context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: display])
        func render(ordered: Bool) throws -> [UInt8] {
            let result = try stream.frame(consumingQueue: ordered ? queue : nil) {
                stream.registerCanvas(image, texture: surface)
                return try pass.render([draw], size: size, lights: [], background: image, ambient: .white,
                                       focalLength: 16, displayBlending: true)
            }
            XCTAssertEqual(pass.colorAttachment != nil, ordered)
            try stream.synchronize()
            var bytes = [UInt8](repeating: 0, count: 8 * 5 * 4)
            context.render(result, toBitmap: &bytes, rowBytes: 32, bounds: image.extent,
                           format: .RGBA8, colorSpace: display)
            return bytes
        }
        let reference = try render(ordered: false)
        XCTAssertTrue(reference.contains(where: { $0 > 0 }))
        for (a, b) in zip(reference, try render(ordered: true)) { XCTAssertLessThanOrEqual(abs(Int(a) - Int(b)), 1) }
    }

    func testLitPlanesResolveOverTheExistingDisplayCanvas() throws {
        try requireMeshOutput()
        let queue = try commands()
        let stream = try SceneCommands(queue: queue)
        let display = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let target = try texture(queue, 8, 5)
        let backdrop = try XCTUnwrap(CIImage(mtlTexture: target, options: [.colorSpace: display]))
        let size = backdrop.extent.size
        let plane = try SceneMesh.plane(size: size, anchor: .zero)
        let pass = try MeshPass(meshes: [plane], stream: stream)
        let color = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 0.5)).cropped(to: backdrop.extent)
        let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: false, color: color,
                            normals: nil, emissive: nil, lighting: true, roughness: 0.7, metalness: 0,
                            emission: 0, reflection: 0, castsShadow: false, imageLighting: .parallel)
        var blue = [Float16](repeating: 0, count: 8 * 5 * 4)
        for i in stride(from: 0, to: blue.count, by: 4) {
            blue[i + 2] = 1
            blue[i + 3] = 1
        }
        target.replace(region: MTLRegionMake2D(0, 0, 8, 5), mipmapLevel: 0, withBytes: &blue, bytesPerRow: 64)
        _ = try stream.frame(consumingQueue: queue) {
            stream.registerCanvas(backdrop, texture: target)
            let image = try pass.render([draw], size: size, lights: [], background: backdrop,
                                        ambient: .white, focalLength: 16, displayBlending: true)
            XCTAssertTrue(stream.texture(for: image) === target)
        }
        try stream.synchronize()
        var pixel = [Float16](repeating: 0, count: 4)
        target.getBytes(&pixel, bytesPerRow: 8, from: MTLRegionMake2D(4, 2, 1, 1), mipmapLevel: 0)
        for (actual, expected) in zip(pixel, [0.5, 0, 0.5, 1]) {
            XCTAssertEqual(Double(actual), expected, accuracy: 0.002)
        }
    }

    func testLargeFlatPuppetsContinueAnExclusiveCanvasAndKeepDepthTests() throws {
        try requireMeshOutput()
        let queue = try commands()
        let stream = try SceneCommands(queue: queue)
        let display = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let view = CGRect(x: 0, y: 0, width: 8, height: 5)
        let plane = try SceneMesh.plane(size: view.size, anchor: .zero)
        let pass = try MeshPass(meshes: [plane, plane], stream: stream)
        let context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: display])
        func solid(_ color: CIColor) throws -> (CIImage, MTLTexture) {
            let pixels = try texture(queue, 8, 5)
            let upload = try XCTUnwrap(queue.makeCommandBuffer())
            context.render(CIImage(color: color), to: pixels, commandBuffer: upload, bounds: view, colorSpace: display)
            upload.commit()
            upload.waitUntilCompleted()
            XCTAssertEqual(upload.status, .completed)
            return (try XCTUnwrap(CIImage(mtlTexture: pixels, options: [.colorSpace: display])), pixels)
        }
        let (foreground, red) = try solid(CIColor(red: 1, green: 0, blue: 0, alpha: 0.5))
        let (rear, green) = try solid(.green)
        var frontModel = matrix_identity_float4x4
        frontModel.columns.3.z = 2
        let front = MeshDraw(index: 0, transform: frontModel, perspective: false, color: foreground,
                             normals: nil, emissive: nil, lighting: false, roughness: 0, metalness: 0,
                             emission: 0, reflection: 0, castsShadow: false,
                             posedVertices: plane.vertices, surfaceTexture: red)
        let back = MeshDraw(index: 1, transform: matrix_identity_float4x4, perspective: false, color: rear,
                            normals: nil, emissive: nil, lighting: false, roughness: 0, metalness: 0,
                            emission: 0, reflection: 0, castsShadow: false,
                            posedVertices: plane.vertices, surfaceTexture: green)
        let (background, blue) = try solid(.blue)
        func render(_ draws: [MeshDraw]) throws -> CIImage {
            try pass.render(draws, size: view.size, lights: [], background: background, ambient: .white,
                            focalLength: 16, displayBlending: true)
        }
        let result = try stream.frame(consumingQueue: queue) {
            stream.registerCanvas(background, texture: blue)
            let image = try render([front, back])
            XCTAssertTrue(stream.texture(for: image) === blue)
            XCTAssertNil(pass.colorAttachment)
            return image
        }
        try stream.synchronize()
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(result, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 4, y: 2, width: 1, height: 1),
                       format: .RGBA8, colorSpace: display)
        for (a, b) in zip(bytes, [128, 0, 128, 255]) { XCTAssertLessThanOrEqual(abs(Int(a) - b), 1) }
        try stream.frame(consumingQueue: queue) {
            stream.registerCanvas(background, texture: blue)
            var alias = front
            alias.surfaceTexture = blue
            let image = try render([alias])
            XCTAssertNil(stream.texture(for: image))
            XCTAssertTrue(stream.texture(for: background) === blue)
            XCTAssertFalse(try XCTUnwrap(pass.colorAttachment) === blue)
        }
        try stream.synchronize()
    }
}
