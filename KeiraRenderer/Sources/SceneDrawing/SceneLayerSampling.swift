// SPDX-License-Identifier: MIT

import CoreImage

/// Texture resolution, distortion detail and mesh coverage are independent
/// from the viewport size and the adaptive presentation budget.
public struct SceneSampling: Sendable, Equatable {
    public enum Tier: String, Sendable { case low, medium, high, ultra }
    public let tier: Tier
    public let maximumDimension: Int
    public let samples: Int

    public init?(tier: Tier, maximumDimension: Int, samples: Int) {
        guard [2048, 4096, 8192, 16384].contains(maximumDimension),
              [1, 2, 4, 8].contains(samples) else { return nil }
        self.tier = tier
        self.maximumDimension = maximumDimension
        self.samples = samples
    }

    public static let standard = SceneSampling(tier: .high, maximumDimension: 8192, samples: 1)!

    /// A second projection follows an image effect on a mesh. Keep a
    /// deformation margin without building a second pyramid of the result.
    enum ImageMeshFilter {
        case perspectiveWarp, shadedPuppet, illuminatedWarp

        var detail: CGFloat {
            switch self {
            case .perspectiveWarp: 2
            case .shadedPuppet: CGFloat(2).squareRoot()
            case .illuminatedWarp: 1.5
            }
        }
    }

    func imageMeshFilter(fitting: CGFloat, stages: Int, warp: Bool, illuminated: Bool,
                         perspective: Bool) -> ImageMeshFilter? {
        // Beyond 2:1 minification keep the normal antialiasing path.
        guard tier == .high || tier == .ultra, fitting >= 0.5, fitting < 0.9, stages > 0 else { return nil }
        if illuminated { return warp ? .illuminatedWarp : nil }
        // A single displacement can stay at source resolution. For a
        // shaded stack limit the intermediate to twice the projected area.
        if warp { return perspective && stages == 1 ? .perspectiveWarp : nil }
        return stages > 1 ? .shadedPuppet : nil
    }

    var warpDetail: CGFloat {
        switch tier {
        case .low: 1.25
        case .medium: 2
        case .high: 4.5
        case .ultra: 8
        }
    }
}

/// Evaluate a displacement at the centers of the final covered pixels.
/// A second fractional translation of an already warped image would blur
/// thin lines. The fractional origin belongs in the UVs, not in a second draw.
struct WarpGrid {
    let bounds: CGRect
    let placement: CGAffineTransform
    let coordinates: SIMD4<Float>

    init?(matrix: CGAffineTransform, size: CGSize, anchor: CGPoint) {
        guard matrix.b == 0, matrix.c == 0, matrix.a > 0, matrix.d > 0 else { return nil }
        let rect = CGRect(x: -size.width * anchor.x, y: -size.height * anchor.y,
                          width: size.width, height: size.height).applying(matrix)
        guard (2...16_384).contains(rect.width), (2...16_384).contains(rect.height),
              abs(rect.minX) <= 16_777_216, abs(rect.minY) <= 16_777_216 else { return nil }
        let x = ceil(rect.minX - 0.5), y = ceil(rect.minY - 0.5)
        let w = ceil(rect.maxX - 0.5) - x, h = ceil(rect.maxY - 0.5) - y
        bounds = CGRect(x: 0, y: 0, width: w, height: h)
        placement = CGAffineTransform(translationX: x, y: y)
        coordinates = SIMD4(Float(w / rect.width), Float(h / rect.height),
                            Float((x - rect.minX) / rect.width), Float((y - rect.minY) / rect.height))
    }
}

/// Filter the decoded image, rather than mixing in independently encoded
/// levels. An authored JPEG mip can have a different compression error or
/// crop. Each successive intermediate represents a 2x2 footprint in its
/// predecessor, including the final partial row of an odd-sized image.
final class SceneLayerSampling {
    // This is optional scratch for one frame. It never borrows the render
    // graph's pass allowance, which may already be needed by later effects.
    private(set) var available = 12_582_912

    private var detailPixels = 4_194_304

    /// A continuous camera zoom should not require a new upload of every
    /// still image on every tick. Round only the intermediate resolution up.
    /// Keep placement and all authored camera coordinates continuous.
    func zoomDetail(_ source: CGRect, target: CGRect, scale: CGFloat, zoom: CGFloat, stages: Int) -> CGRect? {
        guard zoom >= 1, (1...32).contains(stages), source.origin == .zero, source == source.integral,
              (2...16_384).contains(source.width), (2...16_384).contains(source.height) else { return nil }
        let factor = min(1, scale / zoom * (ceil(zoom * 32) / 32))
        let width = ceil(source.width * factor), height = ceil(source.height * factor)
        let extra = (width * height - target.width * target.height) * CGFloat(stages + 1)
        guard width >= target.width, height >= target.height, width * height <= 16_777_216,
              extra > 0, extra <= CGFloat(min(available, detailPixels)) else { return nil }
        detailPixels -= Int(extra)
        available -= Int(extra)
        return CGRect(x: 0, y: 0, width: width, height: height)
    }

    /// Several independent warp passes each interpolate their input. Reserve
    /// a modest amount of the optional scratch budget for a finer working grid.
    /// The graph already charges the display-sized surface for every pass.
    func reserveWarpDetail(_ source: CGRect, scale: CGFloat, stages: Int, caustics: Bool = false,
                           quality: SceneSampling = .standard) -> CGRect? {
        guard source.origin == .zero, source == source.integral,
              (2...16_384).contains(source.width), (2...16_384).contains(source.height),
              scale > 0, scale < 1, ((caustics ? 2 : 3)...32).contains(stages) else { return nil }
        let detail: CGFloat = switch quality.tier {
        case .low: 1
        case .medium: 1.25
        case .high: 1.75
        case .ultra: 2
        }
        let requested = min(1, scale * detail, CGFloat(quality.maximumDimension) / max(source.width, source.height))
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

    /// Keep the original graph charge for the fitted grid. Extra pixels for
    /// the upload and every warp pass come from the optional frame allowance.
    func reserveMeshWarp(_ source: CGRect, fitX: CGFloat, fitY: CGFloat, scale: CGFloat,
                         stages: Int, quality: SceneSampling) -> CGRect? {
        let limit = CGFloat(quality.maximumDimension)
        guard quality.tier == .high || quality.tier == .ultra,
              min(fitX, fitY) >= 0.5, max(fitX, fitY) < 0.9, (0.5...1).contains(scale),
              source.origin == .zero, source == source.integral,
              (2...limit).contains(source.width), (2...limit).contains(source.height),
              source.width * source.height <= 16_777_216, (1...32).contains(stages) else { return nil }
        // The normal fitter already leaves this grid at native resolution.
        if scale >= 0.9 { return source }
        let width = ceil(source.width * scale), height = ceil(source.height * scale)
        let extra = (source.width * source.height - width * height) * CGFloat(stages + 1)
        guard extra <= CGFloat(available - 1_048_576) else { return nil }
        available -= Int(extra)
        return CGRect(x: 0, y: 0, width: width, height: height)
    }

    /// Filtering the source before accumulating its history erases narrow
    /// highlights that should still pass a subsequent Shine threshold.
    /// Charge each additional surface pixel against the shared allowance.
    func reserveTemporalShine(_ source: CGRect, target: CGRect, stages: Int, quality: SceneSampling) -> Bool {
        let limit = CGFloat(quality.maximumDimension)
        guard source.origin == .zero, source == source.integral,
              (2...limit).contains(source.width), (2...limit).contains(source.height),
              source.width * source.height <= 12_582_912,
              target.origin == .zero, target == target.integral,
              (1...source.width).contains(target.width), (1...source.height).contains(target.height),
              (1...32).contains(stages) else { return false }
        let extra = (source.width * source.height - target.width * target.height) * CGFloat(stages)
        guard extra > 0, extra <= CGFloat(available - 1_048_576) else { return false }
        available -= Int(extra)
        return true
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

    /// Keep extra source texels for the displaced lookup. Vary the upload
    /// continuously with the footprint instead of switching to a display-sized
    /// mip just below 1/4 scale. Reserve space for subsequent layers too.
    func warpSource(_ source: CGRect, target: CGRect, quality: SceneSampling, paintedWave: Bool = false) -> CGRect? {
        guard source.origin == .zero, source == source.integral,
              (2...16_384).contains(source.width), (2...16_384).contains(source.height),
              target.origin == .zero, target == target.integral,
              (1...source.width).contains(target.width), (1...source.height).contains(target.height) else { return nil }
        // Allow at least a 2x input grid for large layers so a 4K warp
        // drawn at 1080p can keep the original upload. A single painted
        // wave uses one displaced tap. Preserve its source grid up to 4K
        // to avoid an extra fractional resize. The shared frame allowance
        // and the reserve for later mip reductions still apply.
        let layerLimit = max(paintedWave ? 8_388_608 : 6_291_456, 4 * target.width * target.height)
        let limit = min(max(0, available - 1_048_576), Int(layerLimit))
        let fit = max(target.width / source.width, target.height / source.height)
        let factor = min(1, fit * quality.warpDetail,
                         CGFloat(quality.maximumDimension) / max(source.width, source.height),
                         sqrt(CGFloat(limit) / (source.width * source.height)))
        let result = CGRect(x: 0, y: 0, width: floor(source.width * factor), height: floor(source.height * factor))
        guard result.width >= target.width, result.height >= target.height, result != target,
              reserveSource(result) else { return nil }
        return result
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
        var clip = output
        func direct() -> CIImage { source.placed(by: transform, croppedTo: clip) }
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

        // Clamp sampling at the edge without extending the quad. Compute
        // covered pixel centers before adding any padding to the page.
        if transform.b == 0, transform.c == 0 {
            let quad = source.extent.applying(transform)
            let x = ceil(quad.minX - 0.5), y = ceil(quad.minY - 0.5)
            let width = ceil(quad.maxX - 0.5) - x, height = ceil(quad.maxY - 0.5) - y
            clip = output.intersection(CGRect(x: x, y: y, width: width, height: height))
            guard !clip.isEmpty else { return .empty() }
        }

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
                return place(padded, by: transform.translatedBy(x: 0, y: y), croppedTo: clip)
            }
        }

        // Budget the full pyramid before creating nodes, even if Core Image
        // could prune some tiles. On exhaustion the normal sampler remains
        // available without changing the scene's acceptance or geometry.
        var pixels: CGFloat = upper == lower ? 0 : clip.integral.width * clip.integral.height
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
            // When an axis-aligned mip starts between pixels, rendering the
            // integral clip into a Metal texture can snap its first texel
            // to the clip origin. Keep the fractional edge inside the source
            // through the final affine sample, even at slight minification.
            let fractional = tx.tx != tx.tx.rounded() || tx.ty != tx.ty.rounded()
            let clamp = tx.b == 0 && tx.c == 0 && (fractional || abs(tx.a) > 1 || abs(tx.d) > 1)
            let input = clamp ? image.clampedToExtent().cropped(to: image.extent.insetBy(dx: -1, dy: -1)) : image
            return input.transformed(by: tx, highQualityDownsample: false).cropped(to: clip)
        }
        let first = project(fine)
        guard lower != upper else { return first }
        return first.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: project(levelImage), kCIInputTimeKey: blend
        ]).cropped(to: clip)
    }

    private static func nextSize(_ current: CGSize) -> CGSize {
        CGSize(width: max(1, floor(current.width / 2)), height: max(1, floor(current.height / 2)))
    }
}
