// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

/// Analytic particle profiles used only when no shared directory is present.
/// These approximate small glows, never authored artwork or multi-frame atlases.
enum StandaloneParticle {
    private enum Profile: String {
        case corona = "particle/halo_3"
        case rain = "particle/drop"
        case beam = "particle/beam/beam_1"
        case column = "particle/beam/beam_2"
        case rim = "particle/halo_5"
        case glow = "particle/halo"
        case spark = "particle/halo_2"
        case disc = "particle/halo_6"
        case dot = "particle/chromaticdot"
        case point = "particle/halo_4"

        var width: Int {
            switch self {
            case .rain, .beam, .column: 32
            case .disc, .point: 128
            default: 64
            }
        }

        /// Soft particles combine a focused core and a broad Gaussian fringe.
        /// A high-order Butterworth rolloff keeps the full disc interior bright.
        func opacity(_ r: Double) -> Double {
            switch self {
            case .glow:
                return 145.57 * exp(-pow(r / 0.4913, 2.596)) + 88.91 * exp(-pow(r / 0.437, 2))
            case .disc:
                return 264.05 / (1 + pow(r / 0.7611, 14.444)) - 5.52
            case .point:
                return 178.92 * exp(-pow(r / 0.06968, 2.397)) + 47.25 * exp(-pow(r / 0.5261, 2.041)) - 0.5
            case .rim, .spark, .corona, .rain, .beam, .column, .dot:
                return 255
            }
        }

        func rimOpacity(x: Double, y: Double) -> Double {
            let radius = hypot(x, y)
            let edge = hypot(x + 0.5, y + 0.5)
            let hollow = 340.803 * (1 - exp(-pow(radius / 20.922, 1.746)))
            let band = 6.882 * exp(-pow((radius - 22.718) / 2.665, 2))
            return (hollow + band) / pow(1 + exp((edge - 26.711) / 1.448), 1.669)
        }

        func sparkOpacity(x: Double, y: Double) -> Double {
            let d = hypot(x, y)
            let core = 130.86945 * exp(-pow(d / 4.68198, 4.14383)) + 32.07468 * exp(-pow(d / 6.19088, 5.79505))
            let fringe = 92.397 * exp(-pow(d / 15.65224, 2.18765)) - 0.15414
            // A small fourfold flare is strongest near the edge of the emitter.
            let angle = 4 * atan2(y, x)
            let outer = exp(-pow((d - 31) / 5.5, 2))
            let flare = (0.42 * cos(angle) + 0.13 * cos(2 * angle)) * outer
            return core + fringe + flare + 0.18 * outer - 0.06 * exp(-pow((d - 21) / 4, 2))
        }

        func coronaOpacity(x: Double, y: Double) -> Double {
            let d = hypot(x, y)
            let center = 276.58 * exp(-pow(d / 6.466, 1.823)) + 96.76 * exp(-pow(d / 5.142, 17.52))
            let rim = (26.93 - 0.095 * (x + y)) * exp(-pow(abs(d - 21.905) / 5.106, 2.094))
            return center + rim - 0.63
        }

        func beamOpacity(x: Double, y: Double) -> Double {
            let u = abs(x - 15.5), v = abs(y - 63.5)
            if self == .column {
                let fringe = 53.70 * pow(max(0, 1 - u / 14.636), 1.202) * exp(-pow(v / 59.51, 18.17))
                let line = u < 1 ? 352.025 * exp(-pow(v / 55.823, 9.1)) - 20.91 : 0
                return fringe + line - 1.787
            }
            guard u < 14, v < 62 else { return 0 }
            func lobe(_ width: Double, _ xPower: Double, _ length: Double, _ yPower: Double) -> Double {
                exp(-pow(u / width, xPower) - pow(v / length, yPower))
            }
            let core = 14.603 * lobe(11.147, 1.384, 13.794, 3.832)
            let shaft = 101.654 * lobe(9.388, 2.123, 27.948, 3.0)
            let spill = 119.065 * lobe(25.897, 3.008, 68.315, 18.157)
            let softEdge = 18.548 * lobe(1.372, -1.645, 34.732, 1.696)
            let tail = 110.757 * lobe(8.841, 1.685, 46.645, 5.07)
            return min(245, core + shaft + spill + tail - softEdge - 97.936)
        }

        /// Separate red and cyan emitters by one pixel for chromatic fringes.
        func luminance(_ r: Double) -> Double {
            179.17 * pow(max(0, 1 - pow(r / 1.0104, 1.486)), 1.716) - 3.58
        }
    }

    /// Cross sections along a tapered droplet. Sample the curved head
    /// twice as densely as the tail and interpolate the shape along its axis.
    private struct Rain {
        static let sections: [SIMD8<Double>] = [
            // Center, radius, opacity, edge exponent, asymmetry.
            SIMD8(15.325, 5.047, 1.266, 4.854, -0.117, 0, 0, 0),
            SIMD8(15.268, 3.846, 20.961, 1.873, -0.027, 0, 0, 0),
            SIMD8(15.214, 4.689, 99.418, 2.197, -0.045, 0, 0, 0),
            SIMD8(15.317, 6.173, 187.86, 2.627, -0.046, 0, 0, 0),
            SIMD8(15.441, 7.793, 231.68, 3.312, 0.041, 0, 0, 0),
            SIMD8(15.429, 8.626, 249.94, 4.118, 0.149, 0, 0, 0),
            SIMD8(15.242, 8.773, 252.902, 4.615, 0.168, 0, 0, 0),
            SIMD8(15.103, 7.898, 247.081, 4.114, 0.088, 0, 0, 0),
            SIMD8(14.787, 7.092, 239.428, 3.499, -0.02, 0, 0, 0),
            SIMD8(14.809, 6.364, 218.379, 2.978, 0.014, 0, 0, 0),
            SIMD8(15.05, 5.704, 190.487, 2.594, 0.047, 0, 0, 0),
            SIMD8(15.255, 5.386, 165.344, 2.382, 0.066, 0, 0, 0),
            SIMD8(15.429, 5.238, 139.578, 2.206, 0.086, 0, 0, 0),
            SIMD8(15.441, 5.255, 108.901, 2.098, 0.092, 0, 0, 0),
            SIMD8(15.298, 5.327, 74.977, 2.054, 0.092, 0, 0, 0),
            SIMD8(15.176, 5.264, 46.912, 1.964, 0.079, 0, 0, 0),
            SIMD8(15.127, 5.212, 26.561, 1.887, 0.058, 0, 0, 0),
            SIMD8(14.951, 4.686, 10.271, 1.926, 0.015, 0, 0, 0),
            SIMD8(14.63, 3.278, 2.467, 2.339, -0.006, 0, 0, 0),
            SIMD8(14.62, 3.412, 1.034, 6.927, 0.275, 0, 0, 0),
        ]
        static func section(_ y: Int) -> SIMD8<Double> {
            let position = y < 24 ? Double(y) / 4 : Double(y + 24) / 8
            let i = Int(position), t = position - Double(i)
            let b = sections[i], c = sections[i + 1]
            let m = (c - sections[max(0, i - 1)]) * 0.5
            let n = (sections[min(sections.count - 1, i + 2)] - b) * 0.5
            let blend = t * t * (3 - 2 * t)
            let tangent = m * (1 - t) - n * t
            return b + (c - b) * blend + tangent * (t * (1 - t))
        }
    }

    static func image(_ path: String, budget: Int = .max, maximumDimension: Int = .max) -> CGImage? {
        var key = path.lowercased()
        if key.hasPrefix("materials/") { key.removeFirst("materials/".count) }
        if key.hasSuffix(".tex") { key.removeLast(4) }
        guard let profile = Profile(rawValue: key) else { return nil }
        let width = profile.width, height = (profile == .rain || profile == .beam || profile == .column) ? 128 : width
        guard width <= maximumDimension, height <= maximumDimension, width * height * 4 <= budget else { return nil }
        let radius = Double(width) / 2
        func channel(_ intensity: Double) -> UInt8 {
            UInt8(clamping: Int(intensity.rounded()))
        }
        var rgba = Data(repeating: 255, count: width * height * 4)
        rgba.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                let section = profile == .rain ? Rain.section(y) : .zero
                for x in 0..<width {
                    let index = (y * width + x) * 4
                    let dx = Double(x) - radius, dy = Double(y) - radius
                    if profile == .rain {
                        for i in 0...2 { bytes[index + i] = 253 }
                        let u = (Double(x) - section[0]) / max(0.1, section[1])
                        let falloff = pow(abs(u), max(0.1, section[3])) * exp(section[4] * u)
                        bytes[index + 3] = channel(section[2] * exp(-falloff))
                    } else if profile == .beam || profile == .column {
                        bytes[index + 3] = channel(profile.beamOpacity(x: Double(x), y: Double(y)))
                    } else if profile == .rim {
                        bytes[index + 3] = channel(profile.rimOpacity(x: dx, y: dy))
                    } else if profile == .spark {
                        bytes[index + 3] = channel(profile.sparkOpacity(x: dx + 0.5, y: dy + 0.5))
                    } else if profile == .corona {
                        bytes[index + 3] = channel(profile.coronaOpacity(x: dx + 0.5, y: dy + 0.5))
                    } else if profile == .dot {
                        bytes[index] = channel(profile.luminance(hypot(dx + 1, dy) / radius))
                        let cyan = channel(profile.luminance(hypot(dx, dy) / radius))
                        bytes[index + 1] = cyan
                        bytes[index + 2] = cyan
                    } else {
                        bytes[index + 3] = channel(profile.opacity(hypot(dx + 0.5, dy + 0.5) / radius))
                    }
                }
            }
        }

        // Match unassociated RGBA inputs in SceneInput. Let Core Image apply
        // alpha once, including for thin glows over transparent backgrounds.
        guard let provider = CGDataProvider(data: rgba as CFData),
              let bitmap = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true,
                                   intent: .defaultIntent) else { return nil }
        return bitmap
    }
}
