// SPDX-License-Identifier: MIT

import Foundation

/// A scene-wide, planar wind. Transform the vector through the camera and
/// back to emitter space so rotated and mirrored emitters share its direction.
struct ParticleWind {
    let acceleration: CGSize

    init(_ general: Object, bindings: Bindings) throws {
        guard try bindings.scalar(general, "windenabled") != 0 else {
            acceleration = .zero
            return
        }
        let direction = try bindings.vector(general, "winddirection", Vector(1, 0, 0, 0))
        let strength = try bindings.scalar(general, "windstrength", 1)
        guard direction.z == 0 else { throw SceneDrawingError.unsupported("non-planar particle wind") }
        let length = hypot(direction.x, direction.y)
        guard abs(strength) <= 10_000, strength == 0 || length >= 1e-8 else {
            throw SceneDrawingError.invalid("particle wind")
        }
        acceleration = strength == 0 ? .zero :
            CGSize(width: strength * direction.x / length, height: strength * direction.y / length)
    }
}

/// A velocity-facing sprite. Length limits are multiples of the original
/// height, so setting all three length values to one preserves the shape.
struct SpriteTrail {
    private let length: Double
    private let minimum: Double
    private let maximum: Double

    init(_ renderer: Object, bindings: Bindings, exported: Bool = false) throws {
        let orientation = try renderer.text("orientation", default: "screen")
        guard orientation == "screen", try bindings.scalar(renderer, "flags") == 0 else {
            throw SceneDrawingError.unsupported("sprite trail orientation")
        }
        length = try bindings.scalar(renderer, "length", 1)
        // A stationary desktop trail collapses unless it has an explicit
        // minimum. A separate sprite head, if present, stays visible.
        minimum = try bindings.scalar(renderer, "minlength", exported ? 0 : 1)
        maximum = try bindings.scalar(renderer, "maxlength", 100)
        guard (0...1000).contains(length), (0...1000).contains(minimum),
              (minimum...1000).contains(maximum) else {
            throw SceneDrawingError.invalid("sprite trail length")
        }
    }

    func stretch(at speed: Double) -> Double { (speed * length).clamped(to: minimum...maximum) }
}

/// Root sprite emitters have a private clock. Keep each live particle's
/// unmodulated motion so a new cursor sample can only affect its next step.
/// The birth time distinguishes successive occupants of a reused slot.
final class ParticleForceHistory {
    struct Motion {
        let birth: Double
        let age: Double
        let point: Vector
        let velocity: Vector
    }

    let path = ParticleCursorPath()
    private var previous: [Int: Motion] = [:]
    private var current: [Int: Motion] = [:]

    func begin(_ pointer: Vector?, at time: Double, lifetime: Double, bounds: CGRect) throws {
        _ = try path.record(pointer, at: time, lifetime: min(lifetime, 0.25), bounds: bounds)
        // The cursor path rejects gaps, backward seeks and viewport changes.
        // Only carry over motion from a frame still on this continuous path.
        swap(&previous, &current)
        current.removeAll(keepingCapacity: true)
        if !path.hasPreviousSample {
            previous.removeAll(keepingCapacity: true)
        }
    }

    func motion(for index: Int, birth: Double) -> Motion? {
        guard let sample = previous[index], sample.birth == birth else { return nil }
        return sample
    }

    func remember(_ motion: Motion, for index: Int) {
        current[index] = motion
    }
}

struct ParticleAttraction {
    private let anchor: ParticleAnchor
    private let offset: Vector
    private let strength: Double
    private let radius: Double
    var followsPointer: Bool { anchor.followsPointer && strength != 0 && radius > 0 }

    init(_ item: Object, system: Object, bindings: Bindings) throws {
        guard let id = try Int(exactly: bindings.scalar(item, "controlpoint")) else {
            throw SceneDrawingError.invalid("particle control point")
        }
        anchor = try ParticleAnchor(id: id, points: system.particleControlPoints(), bindings: bindings)
        offset = try bindings.vector(item, "origin")
        strength = try bindings.scalar(item, "scale")
        radius = try bindings.scalar(item, "threshold", 128)
        guard abs(strength) <= 1_000_000, (0...1_000_000).contains(radius) else {
            throw SceneDrawingError.invalid("particle attraction")
        }
    }

    func acceleration(at position: Vector, pointer: Vector?, points: [Int: Vector] = [:]) -> Vector {
        if anchor.followsPointer && pointer == nil { return .zero }
        let target = anchor.position(pointer, points) + offset
        let delta = target - position
        let distance = hypot(delta.x, delta.y)
        guard distance > 1e-6, distance < radius else { return .zero }
        return delta * (strength * (1 - distance / radius) / distance)
    }
}

/// Planar standard vortex. Interpolate tangential speed between the inner
/// and outer radius, then integrate the resulting angular speed over age.
struct ParticleVortex {
    let audio: ParticleAudio?
    private let anchor: ParticleAnchor
    private let offset: Vector
    private let direction: Double
    private let inner: Double
    private let outer: Double
    private let near: Double
    private let far: Double

    init(_ item: Object, system: Object, bindings: Bindings) throws {
        audio = try ParticleAudio(item, bindings: bindings)
        try item.rejectActive(["flags", "ringshape", "audioresponse"])
        let axis = try bindings.vector(item, "axis", Vector(0, 0, 1, 0))
        guard axis.x == 0, axis.y == 0 else { throw SceneDrawingError.unsupported("non-planar vortex") }
        direction = axis.z < 0 ? -1 : 1
        guard let id = try Int(exactly: bindings.scalar(item, "controlpoint")) else {
            throw SceneDrawingError.invalid("particle control point")
        }
        anchor = try ParticleAnchor(id: id, points: system.particleControlPoints(), bindings: bindings)
        offset = try bindings.vector(item, "offset")
        inner = try bindings.scalar(item, "distanceinner")
        outer = try bindings.scalar(item, "distanceouter", 128)
        near = try bindings.scalar(item, "speedinner", 128)
        far = try bindings.scalar(item, "speedouter")
        guard (0...1_000_000).contains(inner), (inner...1_000_000).contains(outer),
              abs(near) <= 1_000_000, abs(far) <= 1_000_000 else {
            throw SceneDrawingError.invalid("vortex range")
        }
    }

    func apply(to point: inout Vector, velocity: inout Vector, age: Double, pointer: Vector?,
               points: [Int: Vector] = [:], gain: Double = 1) {
        if anchor.followsPointer && pointer == nil { return }
        let origin = anchor.position(pointer, points) + offset
        let delta = point - origin
        let radius = hypot(delta.x, delta.y)
        guard radius > 1e-6 else { return }
        let u = ((radius - inner) / max(1e-6, outer - inner)).clamped(to: 0...1)
        let speed = direction * gain * (near + (far - near) * (u * u * (3 - 2 * u)))
        let angle = speed * age / radius
        let c = cos(angle), s = sin(angle)
        let x = c * delta.x - s * delta.y, y = s * delta.x + c * delta.y
        point.x = origin.x + x
        point.y = origin.y + y
        let vx = velocity.x, vy = velocity.y
        velocity.x = c * vx - s * vy - y * speed / radius
        velocity.y = s * vx + c * vy + x * speed / radius
    }
}

/// The host supplies 64 normalized bins per channel only when audio response
/// is enabled. The particle editor addresses 16 bands per channel.
struct ParticleAudio {
    private let mode: Int
    private let range: Range<Int>
    private let exponent: Double
    private let bounds: Vector

    init?(_ item: Object, bindings: Bindings) throws {
        let raw = try bindings.scalar(item, "audioprocessingmode")
        if raw == 0 { return nil }
        guard let mode = Int(exactly: raw), (1...3).contains(mode),
              let first = try Int(exactly: bindings.scalar(item, "audioprocessingfrequencystart")),
              let last = try Int(exactly: bindings.scalar(item, "audioprocessingfrequencyend", 15)),
              (0...15).contains(first), (first...15).contains(last) else {
            throw SceneDrawingError.invalid("particle audio channels")
        }
        self.mode = mode
        range = (first * 4)..<((last + 1) * 4)
        bounds = try bindings.vector(item, "audioprocessingbounds", Vector(0, 1, 0, 0))
        exponent = try bindings.scalar(item, "audioprocessingexponent", 1)
        guard (0...1).contains(bounds.x), (bounds.x...1).contains(bounds.y),
              (0.001...1000).contains(exponent) else { throw SceneDrawingError.invalid("particle audio response") }
    }

    func gain(_ spectrum: [Float]) -> Double {
        guard spectrum.count == 128 else { return 0 }
        var sum = 0.0
        for bin in range {
            let left = Double(spectrum[bin]), right = Double(spectrum[bin + 64])
            guard left.isFinite, right.isFinite else { return 0 }
            let sample = mode == 1 ? left : (mode == 2 ? right : (left + right) * 0.5)
            sum += sample.clamped(to: 0...1)
        }
        let level = pow(sum / Double(range.count), exponent)
        return bounds.x + (bounds.y - bounds.x) * level
    }
}
