// SPDX-License-Identifier: MIT
import Foundation

/// Tiled four-channel white noise and a band-limited, periodic cloud field.
/// All samples are generated independently of the artist's files.
enum SceneFields {
    private struct Generator {
        var state: UInt64
        mutating func next() -> UInt32 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let value = UInt32(truncatingIfNeeded: ((state >> 18) ^ state) >> 27)
            let shift = Int(state >> 59)
            return (value >> shift) | (value << (32 - shift))
        }
    }

    static let noise: Data = {
        var rng = Generator(state: 531070)
        // A fixed phase keeps small-scale grain away from a flat patch
        // around the UV origin. Preserve the same repeat across all layers.
        var pixels = [UInt32](repeating: 0, count: 256 * 256)
        for y in 0..<256 {
            for x in 0..<256 {
                let row = (y + 256 - 182) % 256
                let column = (x + 256 - 145) % 256
                pixels[row * 256 + column] = rng.next().littleEndian
            }
        }
        return pixels.withUnsafeBytes { Data($0) }
    }()

    static let clouds: Data = {
        var rng = Generator(state: 1779)
        let side = 256
        var samples = [Double](repeating: 0, count: side * side)
        func smooth(_ a: Double) -> Double { a * a * (3 - 2 * a) }
        var weight = 1.0
        for frequency in [2, 4, 8, 16, 32, 64, 128] {
            let grid = (0..<(frequency * frequency)).map { _ in Double(rng.next()) / Double(UInt32.max) - 0.5 }
            let step = side / frequency
            for y in 0..<side {
                let v = smooth(Double(y % step) / Double(step))
                let top = y / step * frequency
                let bottom = (top + frequency) % grid.count
                for x in 0..<side {
                    let u = smooth(Double(x % step) / Double(step))
                    let left = x / step
                    let right = (left + 1) % frequency
                    let a = grid[top + left] * (1 - u) + grid[top + right] * u
                    let b = grid[bottom + left] * (1 - u) + grid[bottom + right] * u
                    samples[y * side + x] += weight * (a * (1 - v) + b * v)
                }
            }
            weight *= 0.545
        }
        let mean = samples.reduce(0, +) / Double(samples.count)
        let variance = samples.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(samples.count)
        let scale = 53 / sqrt(variance)
        var output = Data(capacity: samples.count * 4)
        // Offset the tile as a whole to keep broad highlights and shadows
        // balanced in scenes that only sample a fraction of the field.
        for index in samples.indices {
            let row = side - 1 - ((index / side + 140) % side)
            let column = (index % side + 132) % side
            let sample = samples[row * side + column]
            let luma = UInt8(clamping: Int((126 + (sample - mean) * scale).rounded()))
            output.append(contentsOf: [luma, luma, luma, 255])
        }
        return output
    }()
}
