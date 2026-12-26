// SPDX-License-Identifier: MIT

import Foundation

/// Noise-driven velocity and speed operators. A one-dimensional simplex
/// has two lattice endpoints. Their distance-weighted gradients vary smoothly
/// as particle age advances, without a mutable noise field or elapsed-frame RNG.
struct ParticleRemap {
    private let velocity: Bool
    private let scale: Double
    private let low: Vector
    private let high: Vector
    private let additive: Bool
    let octaves: Int

    init(_ item: Object, bindings: Bindings) throws {
        let output = try item.text("output").lowercased()
        let transform = try item.text("transformfunction").lowercased()
        let flags = try bindings.scalar(item, "flags")
        guard ["velocity", "speed"].contains(output), ["simplexnoise", "fbmnoise"].contains(transform),
              try item.text("operation", default: "remap").lowercased() == "remap",
              (flags == 0 || flags == 3),
              item.keys.allSatisfy(["name", "enabled", "id", "output", "operation", "flags", "transformfunction",
                                   "transforminputscale", "outputrangemin", "outputrangemax"].contains) else {
            throw SceneDrawingError.unsupported("particle remap")
        }
        velocity = output == "velocity"
        additive = flags == 3
        octaves = transform == "fbmnoise" ? 4 : 1
        scale = try bindings.scalar(item, "transforminputscale", 1)
        low = try bindings.vector(item, "outputrangemin")
        high = try bindings.vector(item, "outputrangemax", .white)
    }

    private func noise(_ coordinate: Double, seed: UInt64) -> Double {
        let i = Int(floor(coordinate))
        func contribution(_ index: Int, _ x: Double) -> Double {
            var random = ParticleRandom(state: UInt64(truncatingIfNeeded: index) &* 0xD1342543DE82EF95 ^ seed)
            let w = 1 - x * x
            return x * w * w * w * w * (random.next() * 2 - 1)
        }
        let x = coordinate - Double(i)
        return 3 * (contribution(i, x) + contribution(i + 1, x - 1))
    }

    func apply(to speed: inout Vector, progress: Double, seed: UInt64) {
        var selected = Vector.zero
        for channel in 0..<(velocity ? 3 : 1) {
            var rng = ParticleRandom(state: seed &+ UInt64(channel) &* 0x9E3779B97F4A7C15)
            var coordinate = progress * scale + rng.next() * 256
            var value = 0.0, weight = 1.0, total = 0.0
            for _ in 0..<octaves {
                value += weight * noise(coordinate, seed: rng.state)
                total += weight
                weight *= 0.5
                coordinate *= 2
            }
            let mix = (0.5 + 0.5 * value / total).clamped(to: 0...1)
            selected[channel] = low[channel] + (high[channel] - low[channel]) * mix
        }
        if velocity {
            speed = additive ? speed + selected : selected
        } else {
            let magnitude = hypot(speed.x, speed.y)
            guard magnitude > 1e-6 else { return }
            speed *= (additive ? 1 : 0) + selected.x / magnitude
        }
    }
}
