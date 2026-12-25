// SPDX-License-Identifier: MIT
import CoreGraphics
import Foundation

/// Constant inputs are defined by the operation they perform. Keep the
/// dimensions and sampling flags: effects can read the input texel size.
enum SceneUtilityTexture {
    static func resolve(_ path: String, budget: Int, maximumDimension: Int,
                        generateNoiseFields: Bool = false) throws -> SceneTextureFrames? {
        var key = path[...]
        if key.hasPrefix("materials/") { key = key.dropFirst("materials/".count) }
        if key.hasSuffix(".tex") { key = key.dropLast(4) }
        let side: Int
        let pixel: [UInt8]
        let mid = UInt8.max / 2
        switch key {
        case "util/noise", "util/clouds_256":
            guard generateNoiseFields else { return nil }
            side = 256; pixel = []
        case "util/white": side = 32; pixel = [255, 255, 255, 255]
        case "util/black": side = 32; pixel = [0, 0, 0, 255]
        case "util/noflow": side = 32; pixel = [mid, mid, 0, 255]
        // DXT5 normal maps carry X in alpha and Y in green.
        case "util/flatnormal": side = 16; pixel = [255, mid, 0, mid]
        default: return nil
        }
        guard side <= maximumDimension, side * side * 4 <= budget else {
            throw SceneInputError.limitExceeded("utility texture")
        }
        var data = Data(capacity: side * side * 4)
        switch key {
        case "util/noise": data = SceneFields.noise
        case "util/clouds_256": data = SceneFields.clouds
        default:
            for _ in 0..<(side * side) { data.append(contentsOf: pixel) }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: 4 * side, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw SceneInputError.unreadable }
        return SceneTextureFrames(generatedNoise: key == "util/noise", images: [image], frames: [],
                                  texFormat: key == "util/flatnormal" ? 4 : 0,
                                  repeatsAtEdges: true, logicalSize: CGSize(width: side, height: side))
    }
}
