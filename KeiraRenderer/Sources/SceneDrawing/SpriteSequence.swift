// SPDX-License-Identifier: MIT
import CoreImage

/// Pack a validated, upright atlas once. Different ages can share the
/// same draw call. No subimage is rasterized or uploaded per particle.
struct SpriteSequence {
    struct Draw {
        let sequence: SpriteSequence
        let batch: SpriteBatch
        let tint: Vector
        let opacity: Double

        func append(_ source: CIImage, _ transform: CGAffineTransform, _ color: Vector,
                    _ alpha: Double, _ blend: Blend, progress: Double, seed: UInt64) throws {
            let sample = sequence.sample(progress: progress, seed: seed)
            try batch.appendTile(source, transform, color * tint, alpha * opacity, blend,
                                 page: sequence.page, tile: sample.tile,
                                 edges: sequence.coverage ? SIMD2(-1, 0) : .zero,
                                 transition: SIMD4(sample.transition, sequence.maximumMip))
        }
    }

    let page: CIImage
    private let maximumMip: Float
    private let coverage: Bool
    private let tiles: [(end: Double, uv: SIMD4<Float>)]
    private let multiplier: Double
    private let random: Bool
    private let interpolate: Bool

    init?(_ frames: [Texture.Frame], spec: Object, bindings: Bindings, coverage: Bool = false) throws {
        guard frames.count > 1, let first = frames.first, let last = frames.last, last.end > 0,
              first.source.extent.width * first.source.extent.height <= 16_777_216,
              frames.allSatisfy({ $0.source === first.source && $0.orientation == .up }) else { return nil }
        let mode = (spec["animationmode"] as? String)?.lowercased() ?? "sequence"
        guard mode == "sequence" || mode == "randomframe" else { return nil }
        random = mode == "randomframe"
        interpolate = try bindings.scalar(spec, "noframeblending") == 0 &&
            frames.allSatisfy { $0.bounds.size == first.bounds.size }
        multiplier = try bindings.scalar(spec, "sequencemultiplier", 1).clamped(to: 0...10_000)
        page = first.source
        self.coverage = coverage
        let w = first.source.extent.width, h = first.source.extent.height
        // A mip texel can only be shared safely when its whole footprint
        // fits in one cell. Stop halving at the first odd page or tile edge,
        // including the edges of frames used for interpolation.
        var alignment = (Int(exactly: w) ?? 1) | (Int(exactly: h) ?? 1)
        for frame in frames {
            let r = frame.bounds
            alignment |= (Int(exactly: r.minX) ?? 1) | (Int(exactly: r.minY) ?? 1)
            alignment |= (Int(exactly: r.maxX) ?? 1) | (Int(exactly: r.maxY) ?? 1)
            if alignment & 1 != 0 { break }
        }
        maximumMip = Float(alignment.trailingZeroBitCount)
        tiles = frames.map { frame in
            let r = frame.bounds
            return (frame.end / last.end,
                    SIMD4(Float(r.minX / w), Float(r.minY / h), Float(r.maxX / w), Float(r.maxY / h)))
        }
    }

    func tile(progress: Double, seed: UInt64) -> SIMD4<Float> {
        sample(progress: progress, seed: seed).tile
    }

    private func sample(progress: Double, seed: UInt64) -> (tile: SIMD4<Float>, transition: SIMD3<Float>) {
        if random {
            var rng = ParticleRandom(state: (seed &* 0xD6E8FEB86659FD93) ^ 0xD1B54A32D192ED03)
            return (tiles[min(tiles.count - 1, Int(rng.next() * Double(tiles.count)))].uv, .zero)
        }
        // The multiplier counts cycles over a particle's lifetime. Each
        // frame retains its relative share of the original timeline.
        let cycles = progress * multiplier
        let time = cycles.truncatingRemainder(dividingBy: 1)
        var lo = 0, hi = tiles.count - 1
        while lo < hi {
            let middle = (lo + hi) / 2
            if time < tiles[middle].end { hi = middle } else { lo = middle + 1 }
        }
        let current = tiles[lo].uv
        // Blend across a wrap only when another cycle follows. A one-shot
        // sequence holds its final cel instead of fading back to the first.
        guard interpolate, lo + 1 < tiles.count || floor(cycles) + 1 < multiplier else {
            return (current, .zero)
        }
        let start = lo == 0 ? 0 : tiles[lo - 1].end
        let duration = tiles[lo].end - start
        guard duration > 0, time > start else { return (current, .zero) }
        let next = tiles[lo + 1 < tiles.count ? lo + 1 : 0].uv
        let weight = Float((time - start) / duration)
        return (current, SIMD3(next.x - current.x, next.y - current.y, weight))
    }
}
