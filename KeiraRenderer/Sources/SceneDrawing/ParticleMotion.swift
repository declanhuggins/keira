// SPDX-License-Identifier: MIT

import Foundation

/// Integrate a changing playback rate instead of rescaling the entire
/// history on each audio sample. Pre-roll uses the first rate only.
struct ParticlePlaybackClock {
    let position: Double
    let initialRate: Double

    init(previous: Self?, time: Double, delta: Double, rate: Double) {
        let speed = max(0, rate)
        initialRate = previous?.initialRate ?? speed
        position = previous.map { $0.position + delta * speed } ?? time * speed
    }
}

/// For a fixed lifetime, a full pool admits a new birth only after an older
/// one expires. The pattern repeats every ceil(rate * lifetime) attempts. A
/// burst occupies the earliest slots in the first period. Index accepted births
/// directly so even very dense emitters can seek without replaying history.
struct ParticleBirths {
    let active: Range<Int>
    private let burst: Int
    private let initial: Int
    private let period: Int
    private let width: Int
    private let firstPeriod: Int

    init(attempts: Int, burst: Int, capacity: Int, period: Int?) {
        guard let period, period > 0, capacity < period + burst else {
            let count = attempts + burst
            let end = attempts == 0 ? min(count, capacity) : count
            active = max(0, end - capacity)..<end
            self.burst = 0
            initial = end
            self.period = 1
            firstPeriod = 0
            width = 1
            return
        }
        self.burst = burst
        self.period = period
        width = min(period, capacity)
        // A burst at time zero expires one tick before the first regular
        // birth. Its slots can be reused at tick "period".
        firstPeriod = burst > 0 ? period - 1 : period
        initial = min(capacity, burst + min(firstPeriod, attempts))
        let later = max(0, attempts - firstPeriod)
        let end = initial + (later / period) * width + min(later % period, width)
        active = max(0, end - capacity)..<end
    }

    subscript(rank: Int) -> Int {
        if rank < initial { return rank }
        let i = rank - initial
        return burst + firstPeriod + (i / width) * period + i % width
    }
}

/// Birth-local streams make a frame independent of how many earlier frames
/// were drawn. Motion uses a separate stream from the existing sprite choices.
struct ParticleRandom {
    var state: UInt64

    mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state >> 11) / 9_007_199_254_740_992
    }
}

private struct ParticleInterval {
    let low: Double
    let high: Double

    init(_ item: Object, _ bindings: Bindings, _ field: String, default fallback: ClosedRange<Double>,
         allowed: ClosedRange<Double>, independentBounds: Bool = false) throws {
        low = try bindings.scalar(item, field + "min", fallback.lowerBound)
        let defaultHigh = independentBounds || item[field + "min"] == nil ? fallback.upperBound : low
        high = try bindings.scalar(item, field + "max", defaultHigh)
        guard allowed.contains(low), allowed.contains(high), low <= high else {
            throw SceneDrawingError.invalid("particle \(field) range")
        }
    }

    func value(_ t: Double) -> Double { low + (high - low) * t }
}

struct ParticleModulation {
    var offset = Vector.zero
    var alpha = 1.0
    var size = 1.0
}

// https://docs.wallpaperengine.io/en/scene/particles/component/operator.html
struct ParticleOscillator {
    enum Target: String {
        case position = "oscillateposition"
        case alpha = "oscillatealpha"
        case size = "oscillatesize"
    }
    private let target: Target
    private let frequency: ParticleInterval
    private let phase: ParticleInterval
    private let scale: ParticleInterval
    private let mask: Vector
    private let movingOnly: Bool

    init(_ target: Target, item: Object, bindings: Bindings) throws {
        self.target = target
        frequency = try ParticleInterval(item, bindings, "frequency", default: target == .position ? 1...5 : 1...1,
                                         allowed: 0...10000)
        phase = try ParticleInterval(item, bindings, "phase", default: 0...(2 * .pi), allowed: -10000...10000)
        let defaults: ClosedRange<Double>
        switch target {
        case .position: defaults = 0...0
        case .alpha: defaults = 0...1
        case .size: defaults = 1...1
        }
        // Alpha presets often omit the upper limit of the crest distribution.
        scale = try ParticleInterval(item, bindings, "scale", default: defaults,
                                     allowed: 0...(target == .alpha ? 1 : 65536), independentBounds: target == .alpha)
        mask = try bindings.vector(item, "mask", Vector(1, 1, 0, 0))
        movingOnly = try bindings.scalar(item, "onlywhilemoving") != 0
    }

    func apply(to value: inout ParticleModulation, age: Double, moving: Bool, random: inout ParticleRandom) {
        let rate = frequency.value(random.next())
        let shift = phase.value(random.next())
        switch target {
        case .position:
            let radians = rate * age + shift
            let wave = sin(radians)
            let amplitude = scale.value(random.next())
            if moving || !movingOnly {
                // Y leads X and Z by a quarter turn. A two-axis mask
                // traces an ellipse, including at the instant of birth.
                value.offset += mask * Vector(wave, cos(radians), wave, 0) * amplitude
            }
        case .alpha, .size:
            // These phases are time offsets. Each birth draws one peak
            // between the shared minimum and maximum, stable across frames.
            let cycle = 0.5 + 0.5 * sin(rate * (age + shift))
            let gain = scale.value(random.next() * cycle)
            if target == .alpha { value.alpha *= gain } else { value.size *= gain }
        }
    }
}

/// Planar gusts rotate a shared forward vector at the instant of birth.
/// Two smooth waves approximate the undocumented noise function.
struct ParticleGust {
    private let speed: ParticleInterval
    private let phase: ParticleInterval
    private let heading: Double
    private let direction: Double
    private let scale: Double
    private let noiseSpeed: Double
    private let scalarLaunch: Bool

    init(_ item: Object, bindings: Bindings) throws {
        // Presets such as embers omit both bounds and rely on a randomized launch speed.
        let implicitSpeed = item["speedmin"] == nil && item["speedmax"] == nil
        speed = try ParticleInterval(item, bindings, "speed", default: implicitSpeed ? 100...250 : 1...1,
                                     allowed: 0...1_000_000)
        phase = try ParticleInterval(item, bindings, "phase", default: 0...0, allowed: -10000...10000)
        scale = try bindings.scalar(item, "scale", 1)
        noiseSpeed = try bindings.scalar(item, item["noisespeed"] != nil ? "noisespeed" : "timescale", 1)
        let forward = try bindings.vector(item, "forward", Vector(0, 1, 0, 0))
        let normal = try bindings.vector(item, "normal", Vector(0, 0, 1, 0))
        guard forward.z == 0, hypot(forward.x, forward.y) > 0, normal.x == 0, normal.y == 0,
              normal.z != 0, abs(noiseSpeed) <= 10000, (0...100).contains(scale) else {
            throw SceneDrawingError.unsupported("non-planar or invalid particle gust")
        }
        direction = normal.z > 0 ? 1 : -1
        let offset = try bindings.scalar(item, "offset")
        heading = atan2(forward.y, forward.x) + direction * offset
        scalarLaunch = item.present("forward") == nil && offset == 0
        try item.rejectActive(["audioresponse"])
    }

    func sample(birth: Double, random: inout ParticleRandom, travelScale: Double = 1) -> Vector {
        let t = (birth + phase.value(random.next())) * noiseSpeed
        let turn = 0.7 * sin(t) + 0.3 * sin(2.31 * t)
        let angle = heading + direction * .pi * scale * turn
        let magnitude = speed.value(random.next()) * (scalarLaunch ? travelScale : 1)
        return Vector(cos(angle), sin(angle), 0, 0) * magnitude
    }
}

/// A spatially varying velocity field sampled at the particle's birth point.
/// Integrating waves in closed form costs the same for a seek as for a tick.
struct ParticleTurbulence {
    let audio: ParticleAudio?
    private let speed: ParticleInterval
    private let phase: ParticleInterval
    private let mask: Vector
    private let noiseScale: Double
    private let noiseSpeed: Double

    init(_ item: Object, bindings: Bindings) throws {
        speed = try ParticleInterval(item, bindings, "speed", default: 1...1, allowed: 0...1_000_000)
        phase = try ParticleInterval(item, bindings, "phase", default: 0...0, allowed: -10000...10000)
        mask = try bindings.vector(item, "mask", Vector(1, 1, 0, 0))
        audio = try ParticleAudio(item, bindings: bindings)
        noiseScale = try bindings.scalar(item, item["noisescale"] != nil ? "noisescale" : "scale", 0.01)
        noiseSpeed = try bindings.scalar(item, item["noisespeed"] != nil ? "noisespeed" : "timescale", 1)
        guard (0...10000).contains(noiseScale), abs(noiseSpeed) <= 10000 else {
            throw SceneDrawingError.invalid("particle turbulence")
        }
        try item.rejectActive(["audioresponse"])
    }

    func sample(from point: Vector, birth: Double, age: Double, tangent: Bool,
                random: inout ParticleRandom) -> (displacement: Vector, velocity: Vector) {
        let shift = phase.value(random.next())
        let magnitude = speed.value(random.next())
        func integral(_ spatial: Double, _ frequency: Double) -> Double {
            let half = 0.5 * frequency * age
            let envelope = abs(half) < 1e-6 ? 1 : sin(half) / half
            return age * envelope * sin(spatial + shift + frequency * birth + half)
        }
        let x = point.x * noiseScale, y = point.y * noiseScale
        func field(_ wave: (Double, Double) -> Double) -> Vector {
            let diagonal = wave(1.7 * (x + y), 1.37 * noiseSpeed)
            let dx = 0.7 * wave(y, noiseSpeed) + 0.3 * diagonal
            let dy = 0.7 * wave(.pi / 2 - x, noiseSpeed) - 0.3 * diagonal
            return Vector(dx, dy, 0, 0) * mask * magnitude
        }
        // Use the derivative of the same waves for direction and stretch.
        // Ordinary sprites need only the displacement and consume the same RNG.
        let velocity = tangent ? field { sin($0 + shift + $1 * (birth + age)) } : .zero
        return (field(integral), velocity)
    }
}

/// Integrated coefficients for v' = acceleration - drag * v.
struct ParticleTravel {
    let velocity: Double
    let acceleration: Double
    let damping: Double

    init(age: Double, drag: Double) {
        let x = drag * age
        damping = exp(-x)
        if abs(x) < 1e-5 {
            velocity = age * (1 - x / 2 + x * x / 6)
            acceleration = age * age * (0.5 - x / 6 + x * x / 24)
        } else {
            velocity = -expm1(-x) / drag
            acceleration = (age - velocity) / drag
        }
    }
}
