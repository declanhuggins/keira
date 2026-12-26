// SPDX-License-Identifier: MIT
import CoreImage
import Metal
import XCTest
@testable import SceneDrawing

final class MetalBloomTests: XCTestCase {
    func testOrderedSDRGlowMatchesCoreImageAndKeepsTheCurrentCanvas() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple4),
              device.readWriteTextureSupport == .tier2, let queue = device.makeCommandQueue()
        else { throw XCTSkip("Requires read-write Apple GPU textures") }
        let stream = try SceneCommands(queue: queue)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: space, .cacheIntermediates: false])
        let bloom = try SceneBloom(["bloom": true, "bloomthreshold": 0.65, "bloomstrength": 2,
                                    "bloomtint": "0.84 0.96 0.71"], bindings: Bindings([:]))
        for (w, h) in [(128, 80), (320, 720), (173, 1169)] {
            let bounds = CGRect(x: 0, y: 0, width: w, height: h)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
            let left = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
            let strip = CIImage(color: CIColor(red: 0.49, green: 0.7, blue: 1))
                .cropped(to: CGRect(x: w / 2, y: h / 3, width: w / 5, height: h))
            let source = left.composited(over: strip).composited(over: CIImage(color: .black))
            let upload = try XCTUnwrap(queue.makeCommandBuffer())
            context.render(source, to: texture, commandBuffer: upload, bounds: bounds, colorSpace: space)
            upload.commit()
            upload.waitUntilCompleted()
            XCTAssertEqual(upload.status, .completed)
            let image = try XCTUnwrap(CIImage(mtlTexture: texture, options: [.colorSpace: space]))
            func pixels(_ frame: CIImage) -> [UInt8] {
                var data = [UInt8](repeating: 0, count: w * h * 4)
                context.render(frame, toBitmap: &data, rowBytes: w * 4, bounds: bounds, format: .RGBA8, colorSpace: space)
                return data
            }
            let expected = pixels(bloom.apply(image, time: 0))
            let result = try stream.frame(consumingQueue: queue) {
                stream.registerCanvas(image, texture: texture)
                let output = try bloom.apply(image, time: 0, linearSource: false, stream: stream)
                stream.finishCanvas(output)
                return output
            }
            try stream.synchronize()
            XCTAssertTrue(stream.presentationTexture(for: result) === texture)
            let difference = zip(pixels(result), expected).map { abs(Int($0) - Int($1)) }
            XCTAssertLessThanOrEqual(difference.max() ?? .max, 4, "\(bounds)")
            XCTAssertLessThan(Double(difference.reduce(0, +)) / Double(difference.count), 0.5, "\(bounds)")
        }
    }
}
