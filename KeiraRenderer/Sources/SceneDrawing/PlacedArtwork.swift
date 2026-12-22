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
    private struct Plane {
        let source, fitted: CIImage
        let target: CGRect
        let scroll: Bool
        let uv: SIMD4<Float>?
    }
    private var planes: [Int: Plane] = [:]

    func planeUV(at index: Int) -> SIMD4<Float>? { planes[index]?.uv }
    func planeBounds(at index: Int) -> CGRect { planes[index]?.target ?? .zero }
    private var planeViewport = CGSize.zero

    // Keep linear mipmaps for near-native lit stills. Omit transparent
    // borders when the two finest levels cover the entire projected plane.
    struct LinearPlane {
        let image: CIImage
        let uv: SIMD4<Float>?
    }
    private var trimmed: [Int: (source: CIImage, plane: LinearPlane)] = [:]

    func linearPlane(_ image: CIImage, index: Int, projected: CGSize) -> LinearPlane? {
        let box = image.extent
        guard box.origin == .zero, box == box.integral, (1...16_384).contains(box.width),
              (1...16_384).contains(box.height), box.width <= 2 * projected.width,
              box.height <= 2 * projected.height, Int(box.width).isMultiple(of: 2),
              Int(box.height).isMultiple(of: 2) else { return nil }
        if let hit = trimmed[index], hit.source === image { return hit.plane }
        guard trimmed.count < 32 else { return nil }
        let crop = Self.paintedRegion(image, target: box, scroll: false)
        let plane: LinearPlane
        if crop == box {
            plane = LinearPlane(image: image, uv: nil)
        } else {
            let pixels = image.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            let uv = SIMD4(Float(box.width / crop.width), Float(box.height / crop.height),
                           Float(-crop.minX / crop.width), Float(-crop.minY / crop.height))
            plane = LinearPlane(image: pixels, uv: uv)
        }
        trimmed[index] = (image, plane)
        return plane
    }

    private static func paintedRegion(_ image: CIImage, target: CGRect, scroll: Bool) -> CGRect {
        guard let cg = image.cgImage, cg.bitsPerComponent == 8, cg.bitsPerPixel == 32,
              cg.alphaInfo == .premultipliedLast,
              [.orderDefault, .order32Big].contains(cg.byteOrderInfo),
              cg.width <= 16_384, cg.height <= 16_384, image.extent.size == CGSize(width: cg.width, height: cg.height),
              cg.bytesPerRow >= 4 * cg.width, let data = cg.dataProvider?.data,
              CFDataGetLength(data) / cg.height >= cg.bytesPerRow, let base = CFDataGetBytePtr(data)
        else { return target }
        var left = cg.width, right = 0, first = cg.height, end = 0
        for row in 0..<cg.height {
            let alpha = base + row * cg.bytesPerRow + 3
            var x = 0
            while x < cg.width && alpha[4 * x] == 0 { x += 1 }
            if x == cg.width { continue }
            left = min(left, x)
            first = min(first, row)
            end = row + 1
            var limit = cg.width
            while limit > right && alpha[4 * (limit - 1)] == 0 { limit -= 1 }
            right = max(right, limit)
        }
        guard first < end else { return target }
        let painted = CGRect(x: left, y: cg.height - end, width: right - left, height: end - first)
        if scroll {
            let fit = CGAffineTransform(scaleX: target.width / image.extent.width, y: target.height / image.extent.height)
            var crop = painted.applying(fit).insetBy(dx: -4, dy: -4).integral.intersection(target)
            // With wrapping, a tap at either edge can read the other edge.
            if crop.minX == 0 || crop.maxX == target.maxX { crop.origin.x = 0; crop.size.width = target.width }
            if crop.minY == 0 || crop.maxY == target.maxY { crop.origin.y = 0; crop.size.height = target.height }
            return crop
        }
        // One bilinear tap at mip 1 spans two base texels. Keep an
        // extra transparent pair and align the crop to a 2x2 block.
        return painted.applying(CGAffineTransform(scaleX: 0.5, y: 0.5)).integral
            .insetBy(dx: -2, dy: -2).applying(CGAffineTransform(scaleX: 2, y: 2)).intersection(target)
    }

    func preparePlanes(for viewport: CGSize) {
        guard planeViewport != viewport else { return }
        planeViewport = viewport
        trimmed.removeAll(keepingCapacity: true)
        for index in planes.keys {
            if let saved = entries.removeValue(forKey: ~index) { bytes -= saved.texture.allocatedSize }
        }
        planes.removeAll(keepingCapacity: true)
    }

    /// Fit immutable art once, before applying the moving UVs. A plane's
    /// placement and scroll period still use its full logical dimensions.
    func plane(_ pixels: CIImage, index: Int, projected: CGSize, renderer: SurfaceRenderer,
               scroll: Bool = false) throws -> MTLTexture? {
        let bounds = pixels.extent
        guard bounds.origin == .zero, bounds == bounds.integral,
              projected.width.isFinite, projected.height.isFinite else { return nil }
        let width = min(bounds.width, ceil(projected.width))
        let height = min(bounds.height, ceil(projected.height))
        guard width > 0, height > 0 else { return nil }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        let image: CIImage
        if let saved = planes[index], saved.source === pixels, saved.target == target, saved.scroll == scroll {
            image = saved.fitted
        } else {
            guard planes.count < 32, planes[index] == nil else { return nil }
            let fit = CGAffineTransform(scaleX: width / bounds.width, y: height / bounds.height)
            let fitted = fit.isIdentity ? pixels : pixels.clampedToExtent()
                .transformed(by: fit, highQualityDownsample: true).cropped(to: target)
            let crop = scroll ? Self.paintedRegion(pixels, target: target, scroll: true) : target
            let uv: SIMD4<Float>?
            if crop == target {
                image = fitted
                uv = nil
            } else {
                image = fitted.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                uv = SIMD4(Float(width / crop.width), Float(height / crop.height),
                           Float(-crop.minX / crop.width), Float(-crop.minY / crop.height))
            }
            planes[index] = Plane(source: pixels, fitted: image, target: target, scroll: scroll, uv: uv)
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
