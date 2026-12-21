// SPDX-License-Identifier: MIT

import CoreImage

/// Filter the decoded image, rather than mixing in independently encoded
/// levels. An authored JPEG mip can have a different compression error or
/// crop. Each successive intermediate represents a 2x2 footprint in its
/// predecessor, including the final partial row of an odd-sized image.
final class SceneLayerSampling {
    // This is optional scratch for one frame. It never borrows the render
    // graph's pass allowance, which may already be needed by later effects.
    private(set) var available = 12_582_912

    private var detailPixels = 4_194_304

    /// Several independent warp passes each interpolate their input. Reserve
    /// a modest amount of the optional scratch budget for a finer working grid.
    /// The graph already charges the display-sized surface for every pass.
    func reserveWarpDetail(_ source: CGRect, scale: CGFloat, stages: Int, caustics: Bool = false) -> CGRect? {
        guard source.origin == .zero, source == source.integral,
              (2...16_384).contains(source.width), (2...16_384).contains(source.height),
              (0.25...0.75).contains(scale), ((caustics ? 2 : 3)...32).contains(stages) else { return nil }
        let requested = min(1, scale * 1.75)
        // Caustic lighting often spans a stack of individually animated
        // cutouts. Leave a quarter of the remaining scratch for the next
        // layers instead of consuming it all on the first large surface.
        // Each extra texel is charged once per pass plus the initial upload.
        let extraArea = 0.75 * CGFloat(available) / CGFloat(stages + 1)
        let shared = sqrt(scale * scale + extraArea / (source.width * source.height))
        let fine = caustics ? min(requested, shared) : requested
        let w = ceil(source.width * fine), h = ceil(source.height * fine)
        let base = ceil(source.width * scale) * ceil(source.height * scale)
        guard reserveDetail(area: w * h, base: base, stages: stages) else { return nil }
        return CGRect(x: 0, y: 0, width: w, height: h)
    }

    /// Threshold before minification so narrow bright marks survive the
    /// half-size extraction. Count four half-size passes as an extra stage.
    func reserveShineDetail(_ source: CGRect, target: CGRect, stages: Int) -> Bool {
        guard source.origin == .zero, source == source.integral,
              (2...2048).contains(source.width), (2...2048).contains(source.height),
              target.origin == .zero, target == target.integral,
              (1...source.width).contains(target.width), (1...source.height).contains(target.height),
              (1...32).contains(stages) else { return false }
        return reserveDetail(area: source.width * source.height, base: target.width * target.height,
                             stages: stages + 1)
    }

    private func reserveDetail(area: CGFloat, base: CGFloat, stages: Int) -> Bool {
        // Include the first upload. Large surfaces and additional layers
        // automatically fall back to ordinary fitted sampling.
        let extra = (area - base) * CGFloat(stages + 1)
        guard area <= 1_048_576, extra > 0, extra <= CGFloat(min(available, detailPixels)) else { return false }
        detailPixels -= Int(extra)
        available -= Int(extra)
        return true
    }

    /// A surface warp may read the original art instead of creating a mip
    /// pyramid. Charge the whole upload to the same per-frame allowance.
    func reserveSource(_ rect: CGRect) -> Bool {
        guard rect.origin == .zero, rect == rect.integral,
              (1...16_384).contains(rect.width), (1...16_384).contains(rect.height),
              rect.width * rect.height <= CGFloat(available) else { return false }
        available -= Int(rect.width * rect.height)
        return true
    }

    /// Metal generates a full pyramid for any mesh that can minify. Use the
    /// same bounded allowance as flat layers, across all batches in a frame.
    func reservePyramid(for size: CGSize) -> Bool {
        guard (1...16_384).contains(size.width), (1...16_384).contains(size.height) else { return false }
        var dimensions = size
        var cost = 0
        while dimensions.width > 1 || dimensions.height > 1 {
            dimensions = Self.nextSize(dimensions)
            cost += Int(dimensions.width * dimensions.height)
        }
        guard cost > 0, cost <= available else { return false }
        available -= cost
        return true
    }

    /// Same cost as place() with a single level of reduction. The Metal
    /// compositor can interpolate those samples in the destination tile.
    func reserveHalfLevel(_ size: CGSize, clip: CGRect, fractional: Bool) -> Bool {
        let half = Self.nextSize(size)
        let pixels = half.width * half.height + (fractional ? clip.width * clip.height : 0)
        guard pixels <= CGFloat(available) else { return false }
        available -= Int(pixels)
        return true
    }

    func place(_ source: CIImage, by transform: CGAffineTransform, croppedTo output: CGRect,
               pageSize: CGSize? = nil) -> CIImage {
        func direct() -> CIImage { source.placed(by: transform, croppedTo: output) }
        let size = source.extent.size
        guard source.extent.origin == .zero, source.extent == source.extent.integral,
              (2...16_384).contains(size.width), (2...16_384).contains(size.height),
              output.width > 0, output.height > 0,
              abs(transform.a * transform.d - transform.b * transform.c) > 1e-12 else { return direct() }

        // One output pixel spans the inverse affine's column vectors in
        // source texels. Rotation and reflection leave their lengths intact.
        let inverse = transform.inverted()
        let footprint = max(hypot(inverse.a, inverse.b), hypot(inverse.c, inverse.d))
        guard footprint.isFinite, footprint > 1.00001 else { return direct() }
        let level = min(log2(footprint), floor(log2(max(size.width, size.height))))
        let lower = Int(level.rounded(.down))
        let blend = level - CGFloat(lower)
        let upper = blend > 0.00001 ? lower + 1 : lower
        guard upper > 0 else { return direct() }

        // A logical crop of an aligned atlas page keeps the page's mip
        // grid. Extend only to the next sampling cell, clamping the missing
        // borders. TEX pixels start at the top left, Core Image at the bottom.
        if let pageSize, transform.b == 0, transform.c == 0, abs(transform.a) <= 1, abs(transform.d) <= 1 {
            let cell = CGFloat(1 << upper)
            func padded(_ logical: CGFloat, within physical: CGFloat) -> CGFloat {
                guard physical > logical, physical <= 16_384,
                      physical.truncatingRemainder(dividingBy: cell) == 0 else { return logical }
                return ceil(logical / cell) * cell
            }
            let width = padded(size.width, within: pageSize.width)
            let height = padded(size.height, within: pageSize.height)
            if width != size.width || height != size.height {
                let y = size.height - height
                let padded = source.clampedToExtent().cropped(to: CGRect(x: 0, y: y, width: width, height: height))
                    .transformed(by: CGAffineTransform(translationX: 0, y: -y))
                return place(padded, by: transform.translatedBy(x: 0, y: y), croppedTo: output)
            }
        }

        // Budget the full pyramid before creating nodes, even if Core Image
        // could prune some tiles. On exhaustion the normal sampler remains
        // available without changing the scene's acceptance or geometry.
        var pixels: CGFloat = upper == lower ? 0 : output.integral.width * output.integral.height
        var dimensions = size
        for _ in 0..<upper {
            dimensions = Self.nextSize(dimensions)
            pixels += dimensions.width * dimensions.height
        }
        guard pixels <= CGFloat(available) else { return direct() }
        available -= Int(pixels)

        var levelImage = source
        var fine = source
        for i in 1...upper {
            let previous = levelImage.extent.size
            let next = Self.nextSize(previous)
            let shrink = CGAffineTransform(scaleX: next.width / previous.width, y: next.height / previous.height)
            // The intermediate prevents affine concatenation from skipping
            // the low-pass filter and sampling only four original texels.
            levelImage = levelImage.transformed(by: shrink, highQualityDownsample: false)
                .cropped(to: CGRect(origin: .zero, size: next))
                .insertingIntermediate(cache: false)
            if i == lower { fine = levelImage }
        }
        func project(_ image: CIImage) -> CIImage {
            let tx = transform.scaledBy(x: size.width / image.extent.width, y: size.height / image.extent.height)
            let clamp = tx.b == 0 && tx.c == 0 && (abs(tx.a) > 1 || abs(tx.d) > 1)
            let input = clamp ? image.clampedToExtent().cropped(to: image.extent.insetBy(dx: -1, dy: -1)) : image
            return input.transformed(by: tx, highQualityDownsample: false).cropped(to: output)
        }
        let first = project(fine)
        guard lower != upper else { return first }
        return first.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: project(levelImage), kCIInputTimeKey: blend
        ]).cropped(to: output)
    }

    private static func nextSize(_ current: CGSize) -> CGSize {
        CGSize(width: max(1, floor(current.width / 2)), height: max(1, floor(current.height / 2)))
    }
}
