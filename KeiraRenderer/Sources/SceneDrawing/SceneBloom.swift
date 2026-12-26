// SPDX-License-Identifier: MIT

import CoreImage

/// Work in the graph's extended linear range until the final SDR output step.
/// Generate a pyramid of small highlight buffers for broad, inexpensive halos.
struct SceneBloom {
    let enabled: Bool
    let hdr: Bool
    private let compression: CGFloat
    let standardStrength, standardThreshold: Track
    let hdrStrength, hdrThreshold: Track
    let tint: Track
    var intensity: Track { hdr ? hdrStrength : standardStrength }
    var threshold: Track { hdr ? hdrThreshold : standardThreshold }
    private let scatter: Double
    private let levels: Int
    private let glow = MetalBloom()

    init(_ general: Object, bindings: Bindings) throws {
        // New exports can include two independent bloom profiles. For an
        // SDR surface use the complete SDR profile when both are present.
        // A zero HDR strength disables only its own profile. Windows SDR
        // output still uses the authored standard strength and threshold.
        // Explicit HDR overrides and animated controls remain independent.
        if general["bloomhdr"] == nil, let strength = general["bloomhdrstrength"],
           try bindings.scalar(general, "bloom") != 0 {
            let sdr = general["bloomstrength"] != nil && general["bloomthreshold"] != nil &&
                strength is NSNumber
            hdr = try bindings.scalar(general, "hdr") != 0 && !sdr
        } else {
            hdr = try bindings.scalar(general, "bloomhdr") != 0
        }
        // Preserve the legacy Reinhard response for explicit bloomhdr.
        // For scene HDR, map two units of linear light to SDR white so
        // highlights retain detail without dimming the full scene.
        compression = general["bloomhdr"] == nil ? 0.5 : 1
        enabled = try bindings.scalar(general, "bloom", hdr ? 1 : 0) != 0
        // Both sets of properties can carry scripts and be read by other
        // bindings. Keep registration order stable across HDR option changes.
        func control(_ key: String, _ defaultValue: Double, active: Bool) throws -> Track {
            let value = Vector(repeating: defaultValue)
            if active || (general[key] as? Object)?.present("script") != nil {
                return try bindings.layerTrack(general, key, value)
            }
            // Older exports can leave unusable values in an inactive mode.
            // Never hide script or resource-limit failures.
            do { return try bindings.layerTrack(general, key, value) }
            catch SceneDrawingError.invalid, SceneDrawingError.unsupported {
                return try bindings.layerTrack([:], key, value)
            }
        }
        standardStrength = try control("bloomstrength", 2, active: !hdr)
        standardThreshold = try control("bloomthreshold", 0.65, active: !hdr)
        hdrStrength = try control("bloomhdrstrength", 1, active: hdr)
        hdrThreshold = try control("bloomhdrthreshold", 1, active: hdr)
        tint = try bindings.layerTrack(general, "bloomtint", .white, count: 3)
        scatter = try bindings.scalar(general, "bloomhdrscatter", 0.65).clamped(to: 0...1)
        levels = try hdr ? Int(bindings.scalar(general, "bloomhdriterations", 4).clamped(to: 1...6)) : 1
    }

    var isStatic: Bool {
        standardStrength.isConstant && standardThreshold.isConstant &&
            hdrStrength.isConstant && hdrThreshold.isConstant && tint.isConstant
    }

    func apply(_ image: CIImage, time: Double, linearSource: Bool, stream: SceneCommands?) throws -> CIImage {
        if enabled, !hdr, !linearSource, let stream, stream.hasOrderedConsumer, let canvas = stream.texture(for: image) {
            let strength = intensity.at(time).x.clamped(to: 0...8)
            guard strength > 0 else { return image }
            if let result = try glow.apply(canvas, stream: stream, tint: tint.at(time) * strength,
                                           cutoff: threshold.at(time).x.clamped(to: 0...1)) {
                return result
            }
        }
        return apply(image, time: time, linearSource: linearSource)
    }

    func apply(_ image: CIImage, time: Double, linearSource: Bool = false) -> CIImage {
        if !hdr {
            let strength = intensity.at(time).x.clamped(to: 0...8)
            guard enabled, strength > 0 else { return image }
            let source = linearSource ? image.applyingFilter("CILinearToSRGBToneCurve") : image
            let result = standardGlow(source, time: time, strength: strength)
            return linearSource ? result.applyingFilter("CISRGBToneCurveToLinear") : result
        }
        let output = image.extent
        var result = image
        let amount = intensity.at(time).x.clamped(to: 0...8)
        if enabled && amount > 0 {
            let cutoff = threshold.at(time).x.clamped(to: 0...32)
            let highlights = image.applyingFilter("CIColorMatrix", parameters: [
                "inputBiasVector": CIVector(x: -cutoff, y: -cutoff, z: -cutoff, w: 0)
            ]).applyingFilter("CIColorClamp", parameters: [
                "inputMaxComponents": CIVector(x: 64, y: 64, z: 64, w: 1)
            ])
            let weights = (0..<levels).map { pow(scatter, Double($0)) }
            let total = weights.reduce(0, +)
            for (level, weight) in weights.enumerated() where weight > 0 {
                let divisor = Double(1 << (level + 1))
                let halo = highlights.clampedToExtent()
                    .transformed(by: CGAffineTransform(scaleX: 1 / divisor, y: 1 / divisor))
                    .applyingGaussianBlur(sigma: 2)
                    .transformed(by: CGAffineTransform(scaleX: divisor, y: divisor))
                    .cropped(to: output)
                    .tint(tint.at(time) * (amount * weight / total), alpha: 1)
                // Both branches are opaque. Addition sums premultiplied alpha to
                // two, so restore alpha to one without dimming the summed RGB.
                result = halo.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: result])
                    .tint(.white * 2, alpha: 0.5)
            }
        }
        // Per-channel rolloff in extended linear color.
        let denominator = result.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: compression, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: compression, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: compression, w: 0),
            "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)
        ])
        return denominator.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: result])
    }

    /// Measured with SDR gray ramps, isolated primaries and small white
    /// patches. A single bright channel can illuminate the other channels.
    /// A separate cutoff per component loses that hue and clips blue skies.
    private func standardGlow(_ source: CIImage, time: Double, strength: Double) -> CIImage {
        let bounds = source.extent
        let limit = CIVector(x: 1, y: 1, z: 1, w: 1)
        let base = source.applyingFilter("CIColorClamp", parameters: ["inputMaxComponents": limit])
        let small = base.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25), highQualityDownsample: true)
            .cropped(to: bounds.applying(CGAffineTransform(scaleX: 0.25, y: 0.25)).integral)
        let cutoff = threshold.at(time).x.clamped(to: 0...1)
        let energy = small.applyingFilter("CIMaximumComponent")
            .applyingFilter("CIColorMatrix", parameters: [
                "inputBiasVector": CIVector(x: -cutoff, y: -cutoff, z: -cutoff, w: 0)
            ]).applyingFilter("CIColorClamp", parameters: ["inputMaxComponents": limit])
        // Double chroma around luma before weighting the halo by brightness.
        let color = small.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1.701, y: -0.587, z: -0.114, w: 0),
            "inputGVector": CIVector(x: -0.299, y: 1.413, z: -0.114, w: 0),
            "inputBVector": CIVector(x: -0.299, y: -0.587, z: 1.886, w: 0)
        ])
        let spread = min(14, max(0.5, bounds.height / 160))
        let halo = color.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: energy])
            .tint(tint.at(time) * strength, alpha: 1)
            .applyingFilter("CIColorClamp", parameters: ["inputMaxComponents": limit])
            .clampedToExtent().applyingGaussianBlur(sigma: spread)
            .transformed(by: CGAffineTransform(scaleX: 4, y: 4)).cropped(to: bounds)
        return halo.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: base])
            .tint(.white * 2, alpha: 0.5)
            .applyingFilter("CIColorClamp", parameters: ["inputMaxComponents": limit])
    }
}
