// SPDX-License-Identifier: MIT
import CoreImage
import IOSurface
import Metal

/// Keep the shared display surface on the same tracked Metal queue as scene
/// drawing. On devices without shared textures, use CI's IOSurface renderer.
struct SurfacePresentation {
    private let texture: MTLTexture
    private let bounds: CGRect

    init?(device: MTLDevice, surface: IOSurfaceRef) {
        guard device.supportsFamily(.apple1), IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA,
              IOSurfaceGetBytesPerElement(surface) == 4 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: IOSurfaceGetWidth(surface),
            height: IOSurfaceGetHeight(surface), mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0)
        else { return nil }
        self.texture = texture
        bounds = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
    }

    func encode(_ image: CIImage, using gpu: CIContext, color: CGColorSpace, buffer: MTLCommandBuffer) {
        // CI renders bottom-up into a regular Metal texture, even one backed
        // by an IOSurface. Its direct IOSurface and drawable paths use top-down
        // rows. Match them so the first frame and later frames stay aligned.
        gpu.render(image.oriented(.downMirrored), to: texture, commandBuffer: buffer,
                   bounds: bounds, colorSpace: color)
    }
}
