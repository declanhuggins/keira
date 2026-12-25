// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import XCTest
@testable import SceneDrawing
@testable import SceneInput

final class LitArtworkTests: XCTestCase {
    func testOnlyClampedFilteredStillsExposeSmallerMipForLitPlanes() throws {
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let bounds = CGRect(x: 0, y: 0, width: 2, height: 1)
        let pixels = try XCTUnwrap(context.createCGImage(CIImage(color: .red), from: bounds))
        var frames = SceneTextureFrames(images: [pixels], frames: [])
        var budget = 4096
        XCTAssertNil(try Texture(decoded: frames, remaining: &budget).decodedStill)
        frames.logicalSize = CGSize(width: 4, height: 2)
        let before = budget
        let texture = try Texture(decoded: frames, remaining: &budget)
        XCTAssertEqual(texture.decodedStill?.extent, bounds)
        XCTAssertEqual(texture.frame(at: 0).extent.size, frames.logicalSize)
        XCTAssertEqual(before - budget, pixels.bytesPerRow * pixels.height)
        frames.nearestSampling = true
        XCTAssertNil(try Texture(decoded: frames, remaining: &budget).decodedStill)
        frames.nearestSampling = false
        frames.repeatsAtEdges = true
        XCTAssertNil(try Texture(decoded: frames, remaining: &budget).decodedStill)
    }

    func testSmallerFrameRetryReleasesOversizedScratch() throws {
        guard let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue() else { throw XCTSkip("Metal required") }
        let stream = try SceneCommands(queue: queue)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 512,
                                                                   height: 512, mipmapped: false)
        descriptor.storageMode = .private
        XCTAssertThrowsError(try stream.frame(consumingQueue: queue) {
            _ = try XCTUnwrap(stream.temporary(descriptor))
            throw SceneDrawingError.budget("framebuffer memory")
        } as Void)
        XCTAssertGreaterThan(stream.scratchBytes, 0)
        stream.discardOversizedScratch()
        XCTAssertEqual(stream.scratchBytes, 0)
        descriptor.width = 128
        let small = try stream.frame(consumingQueue: queue) { try XCTUnwrap(stream.temporary(descriptor)) }
        let reused = try stream.frame(consumingQueue: queue) { try XCTUnwrap(stream.temporary(descriptor)) }
        XCTAssertTrue(small === reused)
        XCTAssertEqual(stream.scratchBytes, small.allocatedSize)
    }
}
