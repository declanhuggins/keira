// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput

extension CIImage {
    /// Packed noise stores independent scalar fields. Alpha is another
    /// field, not opacity. Restore RGB before filtering or channel packing.
    func opaqueField() -> CIImage {
        unpremultiplyingAlpha().composited(over: CIImage(color: .black).cropped(to: extent))
    }
}

/// The effect needs six scalar fields. Keep the normal surface pass layout
/// by storing three fields per color texture. All reads still go through
/// SceneArchive, including the four defaults from the user's asset library.
extension SceneResources {
    func causticMaps(_ supplied: [Int: Texture]) throws -> (Texture, Texture)? {
        let standard = (2...5).allSatisfy { supplied[$0] == nil }
        if standard, let stockCaustics { return stockCaustics }
        func source(_ slot: Int, _ path: String) throws -> CIImage {
            let value = try supplied[slot] ?? image(path)
            guard !value.isAnimated else { throw SceneDrawingError.unsupported("animated caustic field") }
            return value.first.opaqueField()
        }
        let cells, randomness, displacement, haze: CIImage
        do {
            cells = try source(2, "pattern/voronoi_local")
            randomness = try source(3, "util/uniform_256")
            displacement = try source(4, "util/perlin_256")
            haze = try source(5, "pattern/voronoi")
        } catch SceneInputError.missing {
            return nil
        }
        func compose(_ fields: [(CIImage, Int)]) -> Texture {
            let edge = min(1024, fields.reduce(CGFloat(1)) { max($0, $1.0.extent.width, $1.0.extent.height) })
            let area = CGRect(x: 0, y: 0, width: edge, height: edge)
            let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
            let axes = [CIVector(x: 1, y: 0, z: 0, w: 0), CIVector(x: 0, y: 1, z: 0, w: 0)]
            var output = CIImage(color: .black).cropped(to: area)
            for (index, pair) in fields.enumerated() {
                let extent = pair.0.extent
                let fit = CGAffineTransform(scaleX: edge / extent.width, y: edge / extent.height)
                    .translatedBy(x: -extent.minX, y: -extent.minY)
                let plane = pair.0.transformed(by: fit).applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": index == 0 ? axes[pair.1] : zero,
                    "inputGVector": index == 1 ? axes[pair.1] : zero,
                    "inputBVector": index == 2 ? axes[pair.1] : zero
                ])
                output = plane.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: output])
            }
            return Texture(output.cropped(to: area))
        }
        let pair = (compose([(cells, 0), (haze, 0), (displacement, 0)]),
                    compose([(randomness, 0), (randomness, 1), (displacement, 1)]))
        if standard { stockCaustics = pair }
        return pair
    }
}
