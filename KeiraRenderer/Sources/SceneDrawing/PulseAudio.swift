// SPDX-License-Identifier: MIT
import Foundation

/// A Pulse uses the same 16-band buffers as SceneScript. Evaluate once per
/// pass so all fragments see the same drive, independent of the scene clock.
final class PulseAudio {
    private let channel: ScriptValue.Channel
    private let first, last, bounds, exponent: Track

    init(mode: Double, parameters: Object, bindings: Bindings) throws {
        switch mode {
        case 1: channel = .left
        case 2: channel = .right
        case 3: channel = .average
        default: throw SceneDrawingError.invalid("Pulse audio channel")
        }
        first = try bindings.track(parameters, "frequencymin", .zero)
        last = try bindings.track(parameters, "frequencymax", .white)
        bounds = try bindings.track(parameters, "audiobounds", Vector(0.5, 1, 0, 0), count: 2)
        exponent = try bindings.track(parameters, "audioexponent", .white)
    }

    func level(at time: Double, spectrum: [Float]) -> Double {
        guard spectrum.count == 128 else { return 0 }
        let start = Int(first.at(time).x.clamped(to: 0...15))
        let end = Int(last.at(time).x.clamped(to: 0...15))
        guard start <= end else { return 0 }
        let bands = start...end
        let total = bands.reduce(0.0) { sum, index in
            sum + channel.level(in: spectrum, resolution: 16, bin: index).clamped(to: 0...1)
        }
        let mean = total / Double(bands.count)
        let edges = bounds.at(time)
        let width = edges.y - edges.x
        let t = width == 0 ? (mean > edges.x ? 1.0 : 0.0) : ((mean - edges.x) / width).clamped(to: 0...1)
        let eased = t * t * (3 - 2 * t)
        return pow(eased, exponent.at(time).x.clamped(to: 0...16))
    }
}
