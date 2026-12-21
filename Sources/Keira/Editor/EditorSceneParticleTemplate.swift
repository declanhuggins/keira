import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Native sprite emitters. Their private material and texture travel with
/// the project, and each duplicate has its own editable instance overrides.
enum EditorSceneParticleTemplate: String, CaseIterable, Codable, Sendable {
    case snow = "Snow", rain = "Rain", embers = "Embers", stars = "Stars", fireflies = "Fireflies"

    var tint: String {
        switch self {
        case .snow: "0.9 0.95 1"
        case .rain: "0.6 0.78 1"
        case .embers: "1 0.32 0.04"
        case .stars: "0.84 0.9 1"
        case .fireflies: "0.78 1 0.28"
        }
    }

    func components(canvas: CGSize) throws -> EditorParticleComponents {
        let width = canvas.width, height = canvas.height
        guard (1...65_536).contains(width), (1...65_536).contains(height) else {
            throw EditorFailure("Check the Scene dimensions.")
        }
        // Units are fractions of the projection per second. The genericparticle
        // pass draws sprites at half the authored size.
        let rate: Int, duration: Double, speed: ClosedRange<Double>, diameter: ClosedRange<Double>
        let startY: Double, spread: Double
        switch self {
        case .snow:
            (rate, duration, speed, diameter) = (30, 6, -0.32 ... -0.18, 5...16)
            (startY, spread) = (0.56, 0.035)
        case .rain:
            (rate, duration, speed, diameter) = (120, 1, -1.9 ... -1.15, 4...7)
            (startY, spread) = (0.56, 0.035)
        case .embers:
            (rate, duration, speed, diameter) = (24, 4, 0.13...0.32, 9...26)
            (startY, spread) = (-0.51, 0.025)
        case .stars:
            (rate, duration, speed, diameter) = (32, 5, -0.002...0.002, 8...32)
            (startY, spread) = (0, 0.5)
        case .fireflies:
            (rate, duration, speed, diameter) = (18, 4, -0.035...0.04, 20...42)
            (startY, spread) = (0, 0.5)
        }
        let scale = min(6, max(0.5, min(width, height) / 1080))
        let drift = width * (self == .stars ? 0.002 : self == .rain ? 0 : 0.025)
        var result = EditorParticleComponents(texture: self)
        result.additive = self != .snow && self != .rain
        result.rate = Double(rate)
        result.warmup = duration
        result.lifetime = .init(duration, duration)
        result.diameter = .init(diameter.lowerBound * scale, diameter.upperBound * scale)
        result.velocityX = .init(-drift, drift)
        result.velocityY = .init(speed.lowerBound * height, speed.upperBound * height)
        result.offsetY = height * startY
        result.spreadX = width * 0.55
        result.spreadY = height * spread
        result.fadeIn = self == .stars || self == .fireflies ? 0.35 : 0.08
        result.fadeOut = 1 - result.fadeIn
        if self == .fireflies {
            result.force = .attraction
            result.strength = 78 * scale
            result.reach = 340 * scale
        }
        return result
    }

    /// A small white sprite with a premultiplied alpha profile. The emitter
    /// supplies tint and opacity. Rain keeps a tall, narrow aspect ratio.
    func sprite() throws -> Data {
        let width = self == .rain ? 8 : 48, height = 48
        var pixels = Data(capacity: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let x = abs(2 * (Double(column) + 0.5) / Double(width) - 1)
                let y = abs(2 * (Double(row) + 0.5) / Double(height) - 1)
                let r = hypot(x, y)
                let alpha: Double
                switch self {
                case .snow: alpha = (1 - r) * 2
                case .rain: alpha = (1 - y * y) * exp(-5 * x * x)
                case .stars: alpha = exp(-6 * r) + (1 - r) * exp(-20 * min(x, y))
                case .embers, .fireflies: alpha = 0.54 * exp(-3.5 * r * r) + exp(-32 * r * r)
                }
                let value = UInt8(min(1, max(0, alpha)) * 255)
                pixels.append(contentsOf: [value, value, value, value])
            }
        }
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: 4 * width, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw EditorFailure("Could not create the particle texture.") }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw EditorFailure("Could not save the particle texture.") }
        return data as Data
    }
}
