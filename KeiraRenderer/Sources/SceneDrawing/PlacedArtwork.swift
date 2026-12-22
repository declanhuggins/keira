// SPDX-License-Identifier: MIT

import CoreImage
import Metal

/// The same static background may be sampled through several mip levels
/// every tick. Keep the final reduction, keyed by its exact display placement.
final class PlacedArtwork {
    private struct Entry {
        let source: CIImage
        let transform: CGAffineTransform
        let modulation: Vector
        let filtered: Bool
        let image: CIImage
        let texture: MTLTexture
    }

    private var entries: [Int: Entry] = [:]
    private var generation = 0
    private(set) var bytes = 0

    func texture(for image: CIImage, index: Int) -> MTLTexture? {
        guard let entry = entries[index], entry.image === image else { return nil }
        return entry.texture
    }

    // Keep a stable identity for the fitted CI graph, including when the
    // normalized source cache supplies its Metal texture. No extra GPU pool.
    private var planes: [Int: (source: CIImage, fitted: CIImage)] = [:]
    private var planeViewport = CGSize.zero

    func preparePlanes(for viewport: CGSize) {
        guard planeViewport != viewport else { return }
        planeViewport = viewport
        for index in planes.keys {
            if let saved = entries.removeValue(forKey: ~index) { bytes -= saved.texture.allocatedSize }
        }
        planes.removeAll(keepingCapacity: true)
    }

    /// Fit immutable art once, before applying the moving UVs. A plane's
    /// placement and scroll period still use its full logical dimensions.
    func plane(_ pixels: CIImage, index: Int, projected: CGSize, renderer: SurfaceRenderer) throws -> MTLTexture? {
        let bounds = pixels.extent
        guard bounds.origin == .zero, bounds == bounds.integral,
              projected.width.isFinite, projected.height.isFinite else { return nil }
        let width = min(bounds.width, ceil(projected.width))
        let height = min(bounds.height, ceil(projected.height))
        guard width > 0, height > 0 else { return nil }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        let image: CIImage
        if let saved = planes[index], saved.source === pixels, saved.fitted.extent == target {
            image = saved.fitted
        } else {
            guard planes.count < 32, planes[index] == nil else { return nil }
            let fit = CGAffineTransform(scaleX: width / bounds.width, y: height / bounds.height)
            image = fit.isIdentity ? pixels : pixels.clampedToExtent()
                .transformed(by: fit, highQualityDownsample: true).cropped(to: target)
            planes[index] = (pixels, image)
        }
        return try moving(image, source: image, index: index, renderer: renderer,
                          modulation: .white, byteSource: true, mipmapped: false)
    }

    func moving(_ image: CIImage, source: CIImage, index: Int, renderer: SurfaceRenderer, modulation: Vector,
                byteSource: Bool, mipmapped: Bool) throws -> MTLTexture? {
        guard image.extent.origin == .zero else { return nil }
        // Negative keys distinguish source images from fitted results. Keep
        // only the latest glyph bitmap if a label changes with the clock.
        let key = ~index
        if let saved = entries[key], saved.source !== source {
            bytes -= saved.texture.allocatedSize
            entries.removeValue(forKey: key)
        }
        let stored = try place(image, index: key, transform: .identity, source: source, renderer: renderer,
                               modulation: modulation, filtered: mipmapped, byteSource: byteSource, mipmapped: mipmapped)
        if let placed = self.texture(for: stored, index: key) { return placed }
        // A raw, immutable source can share the upload already used by
        // surface passes. Crops, tints and mip chains need their own keys.
        if !mipmapped, byteSource, image === source {
            return try renderer.originalTexture(for: image)
        }
        return nil
    }

    func place(_ input: CIImage, index: Int, transform: CGAffineTransform, source: CIImage,
               renderer: SurfaceRenderer, modulation: Vector = .white, filtered: Bool = false,
               byteSource: Bool = false, mipmapped: Bool = false) throws -> CIImage {
        let stream = renderer.stream
        if generation != stream.generation {
            entries.removeAll()
            bytes = 0
            generation = stream.generation
        }
        let bounds = input.extent
        if let saved = entries[index] {
            guard saved.source === source, saved.transform == transform, saved.image.extent == bounds,
                  saved.modulation == modulation, saved.filtered == filtered else {
                return input
            }
            return saved.image
        }
        let capacity = 48 * 1024 * 1024
        guard entries.count < 32, bounds == bounds.integral, !bounds.isEmpty,
              bounds.width <= 16_384, bounds.height <= 16_384,
              bounds.width * bounds.height * (byteSource ? 4 : 8) <= CGFloat(capacity - bytes) else { return input }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: byteSource ? .rgba8Unorm : .rgba16Float, width: Int(bounds.width), height: Int(bounds.height), mipmapped: mipmapped)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = stream.queue.device.makeTexture(descriptor: descriptor),
              bytes + texture.allocatedSize <= capacity,
              let image = CIImage(mtlTexture: texture, options: [.colorSpace: renderer.space]),
              let buffer = stream.commandBuffer() else { return input }
        renderer.context.render(input, to: texture, commandBuffer: buffer, bounds: bounds, colorSpace: renderer.space)
        if texture.mipmapLevelCount > 1 {
            guard let blit = buffer.makeBlitCommandEncoder() else { throw SceneDrawingError.invalid("label mipmaps") }
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        try stream.submit(buffer, pixels: texture.width * texture.height * (mipmapped ? 2 : 1))
        let result = image.transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
        entries[index] = Entry(source: source, transform: transform, modulation: modulation,
                               filtered: filtered, image: result, texture: texture)
        bytes += texture.allocatedSize
        return result
    }
}
