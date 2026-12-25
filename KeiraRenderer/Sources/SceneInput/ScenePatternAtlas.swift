// SPDX-License-Identifier: MIT
import CoreGraphics
import Foundation
import ScenePatterns

enum ScenePatternAtlas {
    // Reuse immutable pages across emitters. Charge every request against
    // its own decode limit even on a cache hit.
    private final class Pages: @unchecked Sendable {
        let images = NSCache<NSString, CGImage>()
        init() { images.totalCostLimit = 24 * 1024 * 1024 }
    }
    private static let pages = Pages()

    static func resolve(_ path: String, budget: Int, maximumDimension: Int) -> SceneTextureFrames? {
        var key = path.lowercased()
        if key.hasPrefix("materials/") { key.removeFirst(10) }
        if key.hasSuffix(".tex") { key.removeLast(4) }
        guard !key.utf8.contains(0), let descriptor = scenePatternLookup(key) else { return nil }
        let spec = descriptor.pointee
        let w = Int(spec.width), h = Int(spec.height), channels = Int(spec.channels)
        let cost = w * h * channels
        guard max(w, h) <= maximumDimension, cost <= budget else { return nil }
        let image: CGImage
        if let cached = pages.images.object(forKey: key as NSString) {
            image = cached
        } else {
            var data = Data(count: cost)
            let success = data.withUnsafeMutableBytes {
                scenePatternDraw(descriptor, $0.bindMemory(to: UInt8.self).baseAddress, cost)
            }
            let alpha: CGImageAlphaInfo = channels == 1 ? .none : .last
            guard success, let provider = CGDataProvider(data: data as CFData),
                  let page = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: channels * 8,
                                     bytesPerRow: w * channels,
                                     space: channels == 4 ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: provider,
                                     decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
            image = page
            pages.images.setObject(page, forKey: key as NSString, cost: cost)
        }
        let columns = Int(spec.columns), rows = Int(spec.rows), count = columns * rows
        let size = CGSize(width: w / columns, height: h / rows)
        var frames = [SceneTextureFrames.Frame]()
        if count > 1 {
            for i in 0..<count {
                let x = (i % columns * w + columns / 2) / columns
                let y = (i / columns * h + rows / 2) / rows
                let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
                frames.append(.init(imageIndex: 0, rect: rect, orientation: .up, displaySize: size,
                                    duration: 1 / Double(count)))
            }
        }
        return SceneTextureFrames(images: [image], frames: frames, texFormat: channels == 1 ? 9 : channels == 2 ? 8 : 0,
                                  repeatsAtEdges: spec.wrap != 0, logicalSize: count == 1 ? size : nil)
    }
}
