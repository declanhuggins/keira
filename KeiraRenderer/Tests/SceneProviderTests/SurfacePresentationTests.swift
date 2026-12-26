// SPDX-License-Identifier: MIT
import CoreImage
import IOSurface
import Metal
import XCTest
@testable import KeiraSceneProvider

final class SurfacePresentationTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 640, height: 482)

    private func surface() throws -> IOSurfaceRef {
        let attributes: [CFString: Any] = [
            kIOSurfaceWidth: Int(bounds.width), kIOSurfaceHeight: Int(bounds.height),
            kIOSurfaceBytesPerElement: 4, kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA
        ]
        return try XCTUnwrap(IOSurfaceCreate(attributes as CFDictionary))
    }

    private func samples(_ surface: IOSurfaceRef) throws -> [UInt32] {
        guard IOSurfaceLock(surface, .readOnly, nil) == 0 else { throw ProviderError.frame }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        return [(80, 60), (560, 60), (80, 422), (560, 422)].map { x, y in
            IOSurfaceGetBaseAddress(surface).load(
                fromByteOffset: y * IOSurfaceGetBytesPerRow(surface) + x * 4, as: UInt32.self)
        }
    }

    func testQueuedSurfaceFramesMatchSynchronousOrientationAndPublishCompletePixels() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple1),
              let queue = device.makeCommandQueue() else { throw XCTSkip("Requires shared Metal textures") }
        let surface = try surface()
        let output = try XCTUnwrap(SurfacePresentation(device: device, surface: surface))
        let context = CIContext(mtlCommandQueue: queue)
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let submissions = DesktopFrameQueue()
        let topLeft = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 120, width: 160, height: 121))
        let bands = topLeft.composited(over: CIImage(color: .blue))
            .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 241))
            .clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 2])
            .cropped(to: bounds)
        context.render(bands, to: surface, bounds: bounds, colorSpace: color)
        let reference = try samples(surface)
        XCTAssertEqual(reference, [0xffff0000, 0xff0000ff, 0xff0000ff, 0xff0000ff])

        let green = CIImage(color: .green).cropped(to: bounds)
        for frame in [green, bands, green, bands] {
            let seed = IOSurfaceGetSeed(surface)
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            output.encode(frame, using: context, color: color, buffer: buffer)
            try submissions.submit(buffer)
            submissions.waitUntilIdle()
            XCTAssertEqual(buffer.status, .completed)
            XCTAssertNotEqual(IOSurfaceGetSeed(surface), seed)
            XCTAssertEqual(try samples(surface), frame === bands ? reference : Array(repeating: 0xff00ff00, count: 4))
        }
    }

    func testDrainFinishesBothSubmittedFramesBeforeReplacement() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple1),
              let queue = device.makeCommandQueue(), let gate = device.makeSharedEvent()
        else { throw XCTSkip("Requires shared Metal textures and events") }
        let old = try surface()
        let next = try surface()
        let output = try XCTUnwrap(SurfacePresentation(device: device, surface: old))
        let context = CIContext(mtlCommandQueue: queue)
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let submissions = DesktopFrameQueue()
        let first = try XCTUnwrap(queue.makeCommandBuffer())
        let second = try XCTUnwrap(queue.makeCommandBuffer())
        let seed = IOSurfaceGetSeed(old)
        first.encodeWaitForEvent(gate, value: 1)
        defer { gate.signaledValue = 1 }
        output.encode(CIImage(color: .red).cropped(to: bounds), using: context, color: color, buffer: first)
        try submissions.submit(first)
        output.encode(CIImage(color: .blue).cropped(to: bounds), using: context, color: color, buffer: second)
        try submissions.submit(second)
        XCTAssertFalse(try submissions.available())
        XCTAssertEqual(IOSurfaceGetSeed(old), seed)
        gate.signaledValue = 1
        submissions.waitUntilIdle()
        XCTAssertTrue(try submissions.available())
        XCTAssertNotEqual(IOSurfaceGetSeed(old), seed)
        let replacement = try XCTUnwrap(SurfacePresentation(device: device, surface: next))
        let third = try XCTUnwrap(queue.makeCommandBuffer())
        replacement.encode(CIImage(color: .white).cropped(to: bounds), using: context, color: color, buffer: third)
        try submissions.submit(third)
        submissions.waitUntilIdle()
        XCTAssertEqual(try samples(old), Array(repeating: 0xff0000ff, count: 4))
        XCTAssertEqual(try samples(next), Array(repeating: 0xffffffff, count: 4))
    }
}
