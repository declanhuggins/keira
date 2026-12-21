// SPDX-License-Identifier: MIT

import CoreImage

/// Three fixed operators for gradient passes. A material can select local
/// textures and bounded parameters, never a filter name or shader source.
struct WorkshopGradient {
    private enum Mode {
        case color(horizontal: Bool)
        case vignette
        case blend(writeAlpha: Bool)
    }

    private let mode: Mode
    private let tracks: [Track]
    private let overlay, mask, ramp: Texture?

    var isStatic: Bool {
        guard tracks.allSatisfy(\.isConstant), overlay?.isAnimated != true, mask?.isAnimated != true,
              ramp?.isAnimated != true else { return false }
        if case .color = mode { return tracks[4].at(0).x == 0 && tracks[5].at(0).x == 0 }
        return true
    }

    init(passes: [Object], bindings: Bindings, resources: SceneResources) throws {
        guard passes.count == 1, let values = passes[0]["constantshadervalues"] as? Object,
              let slots = (passes[0].present("textures") ?? []) as? [Any],
              let flags = (passes[0].present("combos") ?? Object()) as? Object,
              slots.count <= 4, values.count <= 64, flags.count <= 64 else {
            throw SceneDrawingError.invalid("gradient parameters")
        }
        try passes[0].rejectActive(["command", "target", "bind"])
        func scalar(_ key: String, _ value: Double) throws -> Track {
            try bindings.track(values, key, Vector(repeating: value))
        }
        func color(_ key: String) throws -> Track { try bindings.track(values, key, .zero, count: 3) }
        var textures = [Int: Texture]()
        if values["gradientscale"] != nil {
            for (i, item) in slots.enumerated() {
                if item is NSNull || item as? String == "" { continue }
                guard i > 0, let path = item as? String, !path.lowercased().hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("gradient sampler")
                }
                textures[i] = try resources.image(path)
            }
            guard textures[1] != nil else { throw SceneDrawingError.invalid("gradient overlay") }
            mode = try .blend(writeAlpha: bindings.scalar(flags, "WRITEALPHA") != 0)
            tracks = try [scalar("multiply", 1), scalar("alpha", 1), scalar("gradientscale", 0.25)]
        } else if values["Cutout Color"] != nil, slots.isEmpty {
            mode = .vignette
            tracks = try [color("Cutout Color"), scalar("Cutout Alpha", 1), scalar("Cutout Offset", 0.5),
                          scalar("Cutout Scale", 1), scalar("Cutout Skew", 0),
                          scalar("Cutout Skew Shift X", 0.5), scalar("Cutout Skew Shift Y", 0.5),
                          scalar("Cutout Gradient Value 1 (Fade = 0.1)", 0.1),
                          scalar("Cutout Gradient Value 2 (Fade = 0.9)", 0.9)]
        } else if values["Color 1"] != nil, values["Color 2"] != nil, slots.isEmpty {
            mode = try .color(horizontal: bindings.scalar(flags, "AXIS") == 1)
            tracks = try [color("Color 1"), color("Color 2"), scalar("Amount", 1), scalar("Opacity", 1),
                          scalar("Hue Speed", 0), scalar("Oscillate", 0)]
        } else {
            throw SceneDrawingError.invalid("gradient layout")
        }
        overlay = textures[1]
        mask = textures[2]
        ramp = textures[3]
    }

    func apply(to input: CIImage, time: Double) throws -> CIImage {
        let box = input.extent
        guard (1...16384).contains(box.width), (1...16384).contains(box.height),
              box.minX.isFinite, box.minY.isFinite, time.isFinite else {
            throw SceneDrawingError.budget("gradient dimensions")
        }
        let sample = tracks.map { $0.at(time) }
        func color(_ index: Int, _ alpha: Double) -> CIColor {
            let c = sample[index]
            return CIColor(red: c.x.clamped(to: 0...1), green: c.y.clamped(to: 0...1),
                           blue: c.z.clamped(to: 0...1), alpha: alpha.clamped(to: 0...1))
        }
        func atop(_ foreground: CIImage) -> CIImage {
            foreground.applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: input])
                .cropped(to: box)
        }
        switch mode {
        case .color(let horizontal):
            let alpha = (sample[2].x * sample[3].x).clamped(to: 0...1)
            guard alpha > 0 else { return input }
            let t = time.truncatingRemainder(dividingBy: 432_000)
            let shift = 0.25 * sin(t * sample[5].x.clamped(to: -100...100) * 2 * .pi)
            func point(_ value: Double) -> CIVector {
                horizontal ? CIVector(x: box.minX + value * box.width, y: box.midY)
                           : CIVector(x: box.midX, y: box.minY + value * box.height)
            }
            guard var gradient = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": point(shift), "inputPoint1": point(1 + shift),
                "inputColor0": color(0, alpha), "inputColor1": color(1, alpha)
            ])?.outputImage?.cropped(to: box) else { throw SceneDrawingError.unsupported("linear gradient") }
            let hue = (sample[4].x * t).truncatingRemainder(dividingBy: 1) * 2 * .pi
            if hue != 0 { gradient = gradient.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: hue]) }
            return atop(gradient)
        case .vignette:
            let alpha = sample[1].x.clamped(to: 0...1)
            guard alpha > 0 else { return input }
            let offset = sample[2].x.clamped(to: -2...3)
            let scale = abs(sample[3].x).clamped(to: 0.01...10)
            let skew = sample[4].x.clamped(to: -2...2)
            let pivotX = sample[5].x.clamped(to: -2...3), pivotY = sample[6].x.clamped(to: -2...3)
            let low = sample[7].x.clamped(to: -2...2)
            let high = max(low + 0.001, sample[8].x.clamped(to: 0.001...3))
            // The thresholds describe squared UV distance, normalized so
            // the corner of a centered, unit-scale layer is one. Convert
            // the linear radius to that interval before smoothing the fade.
            let unit = max(box.width, box.height)
            let radius = sqrt(0.5 * scale) * unit
            let inner = sqrt(max(0, low)), outer = sqrt(high)
            let span = outer - inner, range = high - low
            guard let gradient = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: offset * unit, y: offset * unit),
                "inputRadius0": inner * radius, "inputRadius1": outer * radius,
                "inputColor0": CIColor.clear, "inputColor1": CIColor.white
            ])?.outputImage else { throw SceneDrawingError.unsupported("radial gradient") }
            let start = sample[3].x < 0 ? alpha : 0.0, delta = alpha - 2 * start
            let tint = color(0, 1)
            let field = gradient.applyingFilter("CIColorPolynomial", parameters: [
                "inputAlphaCoefficients": CIVector(x: max(0, -low) / range, y: 2 * inner * span / range,
                                                    z: span * span / range, w: 0)
            ]).applyingFilter("CIColorPolynomial", parameters: [
                "inputRedCoefficients": CIVector(x: tint.red, y: 0, z: 0, w: 0),
                "inputGreenCoefficients": CIVector(x: tint.green, y: 0, z: 0, w: 0),
                "inputBlueCoefficients": CIVector(x: tint.blue, y: 0, z: 0, w: 0),
                "inputAlphaCoefficients": CIVector(x: start, y: 0, z: 3 * delta, w: -2 * delta)
            ])
            let transform = CGAffineTransform(a: box.width / unit, b: -skew * box.height / unit,
                                              c: skew * box.width / unit, d: box.height / unit,
                                              tx: box.minX - pivotY * skew * box.width,
                                              ty: box.minY + pivotX * skew * box.height)
            return atop(field.transformed(by: transform).cropped(to: box))
        case .blend(let writeAlpha):
            guard let overlay else { throw SceneDrawingError.invalid("gradient sampler") }
            let amount = sample[0].x.clamped(to: 0...1), opacity = sample[1].x.clamped(to: 0...1)
            guard amount > 0, opacity > 0 else { return input }
            func fit(_ texture: Texture) -> CIImage {
                let image = texture.frame(at: time)
                let transform = CGAffineTransform(translationX: box.minX, y: box.minY)
                    .scaledBy(x: box.width / image.extent.width, y: box.height / image.extent.height)
                return image.transformed(by: transform).cropped(to: box)
            }
            let source = fit(overlay)
            let target = writeAlpha ? source : atop(source)
            let coverage: CIImage
            if let ramp {
                // A soft moving threshold reveals low luminance first.
                let width = sample[2].x.clamped(to: 0.001...1)
                let gain = -1 / width, bias = amount * (1 + width) / width
                let rgb = CIVector(x: gain * 0.2126, y: gain * 0.7152, z: gain * 0.0722, w: 0)
                let field = fit(ramp).applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": rgb, "inputGVector": rgb, "inputBVector": rgb,
                    "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
                ]).applyingFilter("CIColorClamp")
                coverage = field.tint(.white * opacity, alpha: 1)
            } else {
                let level = amount * opacity
                coverage = CIImage(color: CIColor(red: level, green: level, blue: level)).cropped(to: box)
            }
            let weight = mask.map { coverage.applyingFilter("CIMultiplyCompositing", parameters: [
                kCIInputBackgroundImageKey: fit($0)
            ]) } ?? coverage
            return target.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: input, kCIInputMaskImageKey: weight
            ]).cropped(to: box)
        }
    }
}
