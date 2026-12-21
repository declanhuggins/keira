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
            try batch.appendTile(source, transform, color * tint, alpha * opacity, blend,
                                 page: sequence.page, tile: sequence.tile(progress: progress, seed: seed),
                                 edges: sequence.coverage ? SIMD2(-1, 0) : .zero)
        }
    }

    let page: CIImage
    private let coverage: Bool
    private let tiles: [(end: Double, uv: SIMD4<Float>)]
    private let multiplier: Double
    private let random: Bool

    init?(_ frames: [Texture.Frame], spec: Object, bindings: Bindings, coverage: Bool = false) throws {
        guard frames.count > 1, let first = frames.first, let last = frames.last, last.end > 0,
              first.source.extent.width * first.source.extent.height <= 16_777_216,
              frames.allSatisfy({ $0.source === first.source && $0.orientation == .up }) else { return nil }
        let mode = (spec["animationmode"] as? String)?.lowercased() ?? "sequence"
        guard mode == "sequence" || mode == "randomframe" else { return nil }
        random = mode == "randomframe"
        multiplier = try bindings.scalar(spec, "sequencemultiplier", 1).clamped(to: 0...10_000)
        page = first.source
        self.coverage = coverage
        let w = first.source.extent.width, h = first.source.extent.height
        tiles = frames.map { frame in
            let r = frame.bounds
            return (frame.end / last.end,
                    SIMD4(Float(r.minX / w), Float(r.minY / h), Float(r.maxX / w), Float(r.maxY / h)))
        }
    }

    func tile(progress: Double, seed: UInt64) -> SIMD4<Float> {
        if random {
            var rng = ParticleRandom(state: (seed &* 0xD6E8FEB86659FD93) ^ 0xD1B54A32D192ED03)
            return tiles[min(tiles.count - 1, Int(rng.next() * Double(tiles.count)))].uv
        }
        // The multiplier counts cycles over a particle's lifetime. Each
        // frame retains its relative share of the original timeline.
        let time = (progress * multiplier).truncatingRemainder(dividingBy: 1)
        var lo = 0, hi = tiles.count - 1
        while lo < hi {
            let middle = (lo + hi) / 2
            if time < tiles[middle].end { hi = middle } else { lo = middle + 1 }
        }
        return tiles[lo].uv
    }
}
