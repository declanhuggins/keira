// SPDX-License-Identifier: MIT

import Foundation

/// The integral of a count animation is the number of nominal emitter
/// intervals that have elapsed. Inverting the same table recovers each
/// particle's birth time, including after pauses and backwards seeks.
struct ParticleSchedule {
    private let duration: Double
    private let loop: Bool
    private let initial: Double
    private let final: Double
    private let area: [Double]
    let peak: Double

    init(_ track: Track, timeline: Object) throws {
        let options = timeline["options"] as? Object ?? timeline
        let mode = try options.text("mode", default: "loop").lowercased()
        guard ["single", "mirror", "loop"].contains(mode) else {
            throw SceneDrawingError.unsupported("particle count clock")
        }
        let last = (timeline["keyframes"] as? [Object])?.last?["frame"]
        let length = try number(options["length"] ?? timeline["frames"] ?? last, field: "count duration", default: 0)
        let fps = try number(options["fps"], field: "fps", default: 30)
        let seconds = length / fps * (mode == "mirror" ? 2 : 1)
        guard (1e-6...1e8).contains(seconds) else { throw SceneDrawingError.invalid("particle count duration") }
        duration = seconds
        loop = mode != "single"
        func sample(_ t: Double) throws -> Double {
            let value = track.at(t).x
            guard value.isFinite else { throw SceneDrawingError.invalid("particle count curve") }
            // A tangent into a zero key can overshoot below zero. During
            // that interval emission is paused, never reversed.
            return max(0, value)
        }
        for key in (timeline["c0"] ?? timeline["keyframes"]) as? [Object] ?? [] {
            guard try number(key["value"], field: "particle count key", default: 0) >= 0 else {
                throw SceneDrawingError.invalid("particle count curve")
            }
        }
        initial = try sample(0)
        final = try sample(seconds)
        // Midpoint integration avoids crossing the loop seam. Include common
        // thirds, halves and quarters exactly in the sampling grid.
        let bins = 768
        let step = seconds / Double(bins)
        var total = 0.0, maximum = max(initial, final)
        var values = [0.0]
        for i in 0..<bins {
            let value = try sample(step * (Double(i) + 0.5))
            total += value * step
            maximum = max(maximum, value)
            values.append(total)
        }
        area = values
        peak = maximum
    }

    func integral(at t: Double) -> Double {
        guard t > 0 else { return t * initial }
        let full = area[area.count - 1]
        if !loop && t >= duration { return full + (t - duration) * final }
        let cycles = floor(t / duration)
        let bin = t.truncatingRemainder(dividingBy: duration) / duration * Double(area.count - 1)
        let index = min(area.count - 2, Int(bin))
        return cycles * full + area[index] + (area[index + 1] - area[index]) * (bin - Double(index))
    }

    func time(at value: Double) -> Double {
        guard value > 0 else { return initial > 0 ? value / initial : 0 }
        let full = area[area.count - 1]
        if !loop && value > full {
            return final > 0 ? duration + (value - full) / final : duration
        }
        guard full > 0 else { return 0 }
        // Find the earliest time on a plateau, including at period boundaries.
        let cycles = max(0, ceil(value / full) - 1)
        let target = value - cycles * full
        var low = 0, high = area.count - 1
        while low + 1 < high {
            let mid = (low + high) / 2
            if area[mid] >= target { high = mid } else { low = mid }
        }
        let delta = area[high] - area[low]
        let fraction = delta > 0 ? ((target - area[low]) / delta).clamped(to: 0...1) : 0
        return (cycles + (Double(low) + fraction) / Double(area.count - 1)) * duration
    }
}
