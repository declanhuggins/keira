// SPDX-License-Identifier: MIT
import simd

private typealias RGB = SIMD3<Float>

private func rgb(_ hex: Int) -> RGB {
    RGB(Float(hex >> 16), Float((hex >> 8) & 255), Float(hex & 255)) / 255
}

private func mix(_ a: RGB, _ b: RGB, _ t: Float) -> RGB {
    a + (b - a) * t
}

private func ramp(_ t: Float, _ stops: [Int]) -> RGB {
    let position = min(1, max(0, t)) * Float(stops.count - 1)
    let i = min(Int(position), stops.count - 2)
    return mix(rgb(stops[i]), rgb(stops[i + 1]), position - Float(i))
}

extension WallpaperImageFilter {
    private func effect(_ c: RGB) -> RGB {
        let y = simd_dot(c, RGB(0.24, 0.68, 0.08))
        let chroma = c - RGB(repeating: y)
        let red = max(0, c.x - c.y)
        let blue = max(0, c.z - c.y)
        let warmth = max(0, c.x - c.z)

        func tone(_ shadows: Int, _ middle: Int, _ lights: Int, _ saturation: Float,
                  black: Int = 0x030405, white: Int = 0xffffff) -> RGB {
            ramp(y, [black, shadows, middle, lights, white]) + chroma * saturation
        }

        switch self {
        case .none:
            return c
        case .retroHandheld:
            // Quantize each channel before mixing to preserve the stepped
            // boundaries between colors of similar brightness.
            func step(_ pivot: Float) -> RGB {
                simd_clamp((c - RGB(repeating: pivot)) * 32 + RGB(repeating: 0.5),
                           .zero, RGB(repeating: 1))
            }
            let quantized = (step(0.344) + step(0.656)) * 0.5
            let level = simd_dot(quantized, RGB(0.299, 0.587, 0.114))
            return ramp(level, [0x201f20, 0x343729, 0x4f553d, 0x60684a, 0x6d7656,
                                0x7d8862, 0x909a71, 0xacb88c, 0xc4cfa0])
        case .hybridThermal:
            // Luminance is a proxy for heat. Separate warm surfaces from equally
            // bright sky and water while keeping detail in the cooler shadows.
            let heat = y + 0.21 * red + 0.06 * warmth - 0.13 * blue
            return ramp(heat, [0x030619, 0x10275e, 0x007989, 0x39d6ae, 0xffcf43,
                               0xff651e, 0xe91748, 0xff9aa2, 0xffffee])
        case .nightVision:
            return ramp(y.squareRoot(), [0x010905, 0x054b2e, 0x2dc866, 0x96ff97, 0xf2ffe2])
        case .neonTrace:
            // Signed high-pass detail is centered on middle gray by the spatial pass.
            return ramp(y, [0xffedfc, 0xff4bd7, 0xcd1c95, 0x52195b, 0x05071a,
                            0x1264ae, 0x06ebfa, 0x87ffef, 0xf6fffd])
        case .inkPrint:
            let ink = y + 0.10 * red
            return rgb(ink < 0.22 ? 0x151935 : ink < 0.41 ? 0x3b4163 : ink < 0.62 ? 0xf25442 : 0xffedc3)
        case .glassMosaic:
            return tone(0x2f3253, 0x8095a3, 0xeac58c, 1.30, black: 0x100827)
        case .dreamBloom:
            return tone(0x443968, 0xb180a0, 0xf7c9b6, 0.93, black: 0x170e29, white: 0xfff6e2)
        case .silverScreen:
            return tone(0x28282a, 0x88888a, 0xd9d9d8, 0, black: 0x050506)
        case .softFocus:
            return tone(0x293040, 0x51586a, 0x838794, 0.64, black: 0x090b15, white: 0xcac7ce)
        default:
            preconditionFailure("Classic grades use the tone and hue curves")
        }
    }

    // Keep the midpoint and quarter-tone knots exact while limiting each
    // cached table to 250 KB, including the identity table for strength edits.
    static let paletteDimension = 25

    /// Float RGBA with red as the innermost dimension, as required by CIColorCube.
    func makePalette() -> [Float] {
        let size = Self.paletteDimension
        let grade = classicGrade
        var samples = [Float]()
        samples.reserveCapacity(size * size * size * 4)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let input = RGB(Float(r), Float(g), Float(b)) / Float(size - 1)
                    let color = simd_clamp(grade?.apply(input) ?? effect(input), RGB.zero, RGB(repeating: 1))
                    samples.append(color.x)
                    samples.append(color.y)
                    samples.append(color.z)
                    samples.append(1)
                }
            }
        }
        return samples
    }
}
