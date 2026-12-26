// SPDX-License-Identifier: MIT

/// Each animated layer starts on the global playback clock. Only a
/// successful mutation starts a private clock. Like shared properties,
/// the clocks are staged for the frame and rolled back on script failure.
final class ScriptTextureAnimations {
    private struct Clock {
        var anchor = 0.0
        var position = 0.0
        var rate = 1.0
        var playing = true

        func offset(_ time: Double, duration: Double) -> Double {
            let elapsed = playing ? (time - anchor) * rate : 0
            let value = (position + elapsed).truncatingRemainder(dividingBy: duration)
            return value < 0 ? duration + value : value
        }

        func frame(_ time: Double, timing: [Double]) -> Int {
            let position = offset(time, duration: timing[timing.count - 1])
            var low = 0, high = timing.count - 1
            while low < high {
                let mid = (low + high) / 2
                if position < timing[mid] { high = mid } else { low = mid + 1 }
            }
            return low
        }
    }

    private var clocks: [Int: Clock]
    init(_ previous: ScriptTextureAnimations? = nil) { clocks = previous?.clocks ?? [:] }

    func selectedFrame(layer: Int, at time: Double, timing: [Double]) -> Int? {
        guard !timing.isEmpty else { return nil }
        return clocks[layer]?.frame(time, timing: timing)
    }

    func rate(_ index: Int) -> Double { clocks[index]?.rate ?? 1 }

    func update(_ index: Int, method: SceneScriptProgram.Method?, args: [ScriptValue],
                frame: ScriptFrame) throws -> ScriptValue {
        guard let timing = frame.layers[index]?.frameEnds, let duration = timing.last, duration > 0 else {
            throw SceneDrawingError.unsupported("SceneScript texture animation")
        }
        var clock = clocks[index] ?? Clock()
        clock.position = clock.offset(frame.time, duration: duration)
        clock.anchor = frame.time
        switch (method, args.count) {
        case (.getFrame, 0): return .number(Double(clock.frame(frame.time, timing: timing)))
        case (.isPlaying, 0): return .boolean(clock.playing)
        case (.setFrame, 1):
            guard let requested = try Int(exactly: args[0].scalar()), timing.indices.contains(requested) else {
                throw SceneDrawingError.invalid("SceneScript texture frame")
            }
            clock.position = requested == 0 ? 0 : timing[requested - 1]
        case (.play, 0): clock.playing = true
        case (.pause, 0): clock.playing = false
        case (.stop, 0):
            clock.playing = false
            clock.position = 0
        case (.join, 0):
            clocks.removeValue(forKey: index)
            return .undefined
        case (nil, 1):
            let rate = try args[0].scalar()
            guard abs(rate) <= 1000 else { throw SceneDrawingError.budget("SceneScript texture rate") }
            clock.rate = rate
        default: throw ScriptValue.invalid
        }
        clocks[index] = clock
        return .undefined
    }
}
