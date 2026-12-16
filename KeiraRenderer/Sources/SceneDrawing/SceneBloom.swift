// SPDX-License-Identifier: MIT

import CoreImage

/// Work in the graph's extended linear range until the final SDR output step.
/// Generate a pyramid of small highlight buffers for broad, inexpensive halos.
struct SceneBloom {
    private let enabled: Bool
    let hdr: Bool
    private let intensity: Track
    private let threshold: Track
    private let tint: Track
    private let scatter: Double
    private let levels: Int

    init(_ general: Object, bindings: Bindings) throws {
        hdr = try bindings.scalar(general, "bloomhdr") != 0
        enabled = try bindings.scalar(general, "bloom", hdr ? 1 : 0) != 0
        intensity = try bindings.track(general, hdr ? "bloomhdrstrength" : "bloomstrength", .white)
        threshold = try bindings.track(general, hdr ? "bloomhdrthreshold" : "bloomthreshold",
                                       Vector(repeating: hdr ? 1 : 0.7))
        tint = try bindings.track(general, "bloomtint", .white, count: 3)
        scatter = try bindings.scalar(general, "bloomhdrscatter", 0.65).clamped(to: 0...1)
        levels = try hdr ? Int(bindings.scalar(general, "bloomhdriterations", 4).clamped(to: 1...6)) : 1
    }

    var isStatic: Bool { intensity.isConstant && threshold.isConstant && tint.isConstant }

    func apply(_ image: CIImage, time: Double, scale: Double) -> CIImage {
        let output = image.extent
        var result = image
        let amount = intensity.at(time).x.clamped(to: 0...8)
        if enabled && amount > 0 {
            let cutoff = threshold.at(time).x.clamped(to: 0...32)
            let highlights = image.applyingFilter("CIColorMatrix", parameters: [
                "inputBiasVector": CIVector(x: -cutoff, y: -cutoff, z: -cutoff, w: 0)
            ]).applyingFilter("CIColorClamp", parameters: [
                "inputMaxComponents": CIVector(x: hdr ? 64 : 1, y: hdr ? 64 : 1, z: hdr ? 64 : 1, w: 1)
            ])
            let weights = (0..<levels).map { pow(scatter, Double($0)) }
            let total = weights.reduce(0, +)
            for (level, weight) in weights.enumerated() where weight > 0 {
                let divisor = Double(1 << (level + 1))
                let halo = highlights.clampedToExtent()
                    .transformed(by: CGAffineTransform(scaleX: 1 / divisor, y: 1 / divisor))
                    .applyingGaussianBlur(sigma: hdr ? 2 : 4 * min(4, scale))
                    .transformed(by: CGAffineTransform(scaleX: divisor, y: divisor))
                    .cropped(to: output)
                    .tint(tint.at(time) * (amount * weight / total), alpha: 1)
                // Both branches are opaque. Addition sums premultiplied alpha to
                // two, so restore alpha to one without dimming the summed RGB.
                result = halo.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: result])
                    .tint(.white * 2, alpha: 0.5)
            }
        }
        guard hdr else { return result }
        // Reinhard mapping per channel. Both operands stay in extended linear color.
        let denominator = result.applyingFilter("CIColorMatrix", parameters: [
            "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)
        ])
        return denominator.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: result])
    }
}
