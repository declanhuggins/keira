// SPDX-License-Identifier: MIT

import CoreImage

/// Evaluate the exported adjustment controls in display RGB. Opacity and
/// channel influence interpolate each matrix row against its identity row.
/// A separate mask limits the whole adjustment.
final class WorkshopColorGrade {
    private let brightness, contrast, saturation, opacity, channels: Track
    private let gamma, temperature, tint: Track
    private let mask: Texture?

    var isStatic: Bool {
        [brightness, contrast, saturation, opacity, channels, gamma, temperature, tint]
            .allSatisfy(\.isConstant) && mask?.isAnimated != true
    }

    init(passes: [Object], bindings: Bindings, resources: SceneResources) throws {
        guard passes.count == 1, let values = passes[0]["constantshadervalues"] as? Object,
              Set(values.keys).isSubset(of: ["Brightness", "Contrast", "Saturation", "Opacity",
                  "Channel influence", "Corrected display gamma", "Color temperature", "White balance tint"]),
              let textures = (passes[0].present("textures") ?? []) as? [Any], textures.count <= 2 else {
            throw SceneDrawingError.invalid("color grading")
        }
        try passes[0].rejectActive(["command", "target", "bind"])
        var matte: Texture?
        for (i, item) in textures.enumerated() {
            if item is NSNull || item as? String == "" { continue }
            guard i == 1, let path = item as? String, !path.lowercased().hasPrefix("_rt_") else {
                throw SceneDrawingError.unsupported("color grading sampler")
            }
            matte = try resources.image(path)
        }
        mask = matte
        brightness = try bindings.track(values, "Brightness", .zero)
        contrast = try bindings.track(values, "Contrast", .zero)
        saturation = try bindings.track(values, "Saturation", .zero)
        opacity = try bindings.track(values, "Opacity", .white)
        channels = try bindings.track(values, "Channel influence", .white, count: 3)
        gamma = try bindings.track(values, "Corrected display gamma", Vector(repeating: 2.2))
        temperature = try bindings.track(values, "Color temperature", .zero)
        tint = try bindings.track(values, "White balance tint", .zero)
    }

    func apply(to input: CIImage, time: Double) throws -> CIImage {
        let alpha = opacity.at(time).x.clamped(to: 0...1)
        let weights = channels.at(time)
        guard alpha > 0, weights.x > 0 || weights.y > 0 || weights.z > 0 else { return input }
        let kelvin = 6500 + temperature.at(time).x.clamped(to: -1...1) * 4000 * alpha
        let shift = tint.at(time).x.clamped(to: -1...1) * 100 * alpha
        // A lazy filter can be evaluated by either the display compositor
        // or a linear-light mesh upload. Keep the same mid-gray contrast
        // pivot and gamma in both paths.
        guard let display = CGColorSpace(name: CGColorSpace.extendedSRGB),
              var image = input.matchedFromWorkingSpace(to: display) else {
            throw SceneDrawingError.unsupported("color grading input space")
        }
        let source = image
        if kelvin != 6500 || shift != 0 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: kelvin, y: shift)
            ])
        }
        // Exposure acts on the source. Contrast then pivots around a
        // fixed display mid-gray, even when exposure is animated.
        let exposure = 1 + brightness.at(time).x.clamped(to: -1...1)
        let slope = 1 + contrast.at(time).x.clamped(to: -1...3)
        let gain = exposure * slope
        let color = 1 + saturation.at(time).x.clamped(to: -1...3)
        let offset = 0.5 * (1 - slope)
        let luma = Vector(0.2126, 0.7152, 0.0722, 0)
        var matrix = [String: CIVector]()
        var bias = Vector.zero
        for (i, key) in ["inputRVector", "inputGVector", "inputBVector"].enumerated() {
            // Opacity controls both the individual adjustment and the
            // blend back onto the source. A half setting applies a quarter
            // of the correction before accounting for layer coverage.
            let amount = alpha * alpha * weights[i].clamped(to: 0...1)
            var row = luma * (gain * (1 - color) * amount)
            row[i] += 1 + (gain * color - 1) * amount
            matrix[key] = CIVector(x: row.x, y: row.y, z: row.z, w: 0)
            bias[i] = offset * amount
        }
        matrix["inputBiasVector"] = CIVector(x: bias.x, y: bias.y, z: bias.z, w: 0)
        var graded = image.applyingFilter("CIColorMatrix", parameters: matrix)
            .applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputMaskImageKey: source, kCIInputBackgroundImageKey: source
            ]).cropped(to: input.extent)
        // Display correction operates on the final adjusted values.
        let power = 2.2 / gamma.at(time).x.clamped(to: 0.4...8)
        if power != 1 {
            graded = graded.applyingFilter("CIGammaAdjust", parameters: ["inputPower": power])
        }
        // Keep a partially covered bright texel from contributing more
        // than its coverage when it is composited onto the next layer.
        graded = graded.applyingFilter("CIColorClamp")
        guard let result = graded.matchedToWorkingSpace(from: display) else {
            throw SceneDrawingError.unsupported("color grading output space")
        }
        guard let mask else { return result }
        let matte = mask.frame(at: time)
        let placement = CGAffineTransform(translationX: input.extent.minX, y: input.extent.minY)
            .scaledBy(x: input.extent.width / matte.extent.width, y: input.extent.height / matte.extent.height)
        return result.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputMaskImageKey: matte.transformed(by: placement), kCIInputBackgroundImageKey: input
        ]).cropped(to: input.extent)
    }
}
