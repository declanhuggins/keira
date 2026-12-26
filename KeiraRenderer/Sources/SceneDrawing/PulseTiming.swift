// SPDX-License-Identifier: MIT

/// Stock Pulse exports changed their noise velocity and phase in separate
/// revisions. Identify the bounded program pair without executing its source.
enum PulseTiming {
    case original, slowNoise, current

    init(pair: String?) {
        switch pair {
        case "9c230003b8370f05e07591047bdef7eff9f2d04e8b9c620726c8c888a2eaf0ac",
             "d2d7d09e42add3b9045c8ef182ad53e142bac594f89f79acbc3915ed76ad641c":
            self = .original
        case "ac951018eece7dd0306eb317e97a8e98f9ecb16b229fba47442ef682c156e316":
            self = .slowNoise
        default:
            self = .current
        }
    }

    var defaultNoiseSpeed: Double { self == .original ? 0.1 : 0.5 }

    // The fixed Metal operator uses a negative cosine. The first two
    // revisions instead start at the midpoint of a rising sine.
    var phaseOffset: Float { self == .current ? 0 : .pi / 2 }

    func noiseVelocity(speed: Float) -> SIMD2<Float> {
        // The texture origin is at the bottom of the Metal surface.
        self == .original ? SIMD2(speed, -0.333 * speed) : SIMD2(speed / 12, -speed / 36)
    }
}
