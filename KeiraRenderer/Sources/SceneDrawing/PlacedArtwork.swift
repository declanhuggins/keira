// SPDX-License-Identifier: MIT

import CoreImage
import Metal

/// The same static background may be sampled through several mip levels
/// every tick. Keep the final reduction, keyed by its exact display placement.
final class PlacedArtwork {
    private struct Entry {
        let source: CIImage
        let transform: CGAffineTransform
        let image: CIImage
    }

    private var entries: [Int: Entry] = [:]
    private var generation = 0
    private(set) var bytes = 0

    func place(_ input: CIImage, index: Int, transform: CGAffineTransform, source: CIImage,
               renderer: SurfaceRenderer) throws -> CIImage {
        let stream = renderer.stream
        if generation != stream.generation {
            entries.removeAll()
            bytes = 0
            generation = stream.generation
        }
        let bounds = input.extent
        if let saved = entries[index] {
            guard saved.source === source, saved.transform == transform, saved.image.extent == bounds else {
                return input
            }
            return saved.image
        }
        let capacity = 48 * 1024 * 1024
        guard entries.count < 32, bounds == bounds.integral, !bounds.isEmpty,
              bounds.width * bounds.height * 8 <= CGFloat(capacity - bytes) else { return input }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: Int(bounds.width), height: Int(bounds.height), mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = stream.queue.device.makeTexture(descriptor: descriptor),
              bytes + texture.allocatedSize <= capacity,
              let image = CIImage(mtlTexture: texture, options: [.colorSpace: renderer.space]),
              let buffer = stream.commandBuffer() else { return input }
        renderer.context.render(input, to: texture, commandBuffer: buffer, bounds: bounds, colorSpace: renderer.space)
        try stream.submit(buffer, pixels: texture.width * texture.height)
        let result = image.transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
        entries[index] = Entry(source: source, transform: transform, image: result)
        bytes += texture.allocatedSize
        return result
    }
}
