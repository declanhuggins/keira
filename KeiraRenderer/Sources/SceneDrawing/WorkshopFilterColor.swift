// SPDX-License-Identifier: MIT

import CoreImage

extension WorkshopFilter {
    private func audioLevel(_ spectrum: [Float], frame f: WorkshopFrame) throws -> Double {
        guard usesSpectrum, !spectrum.isEmpty else { return 0 }
        guard spectrum.count == 128, spectrum.allSatisfy(\.isFinite) else {
            throw SceneDrawingError.invalid("filter spectrum")
        }
        let start = f.scalar("frequencymin", f.scalar("minfreqrange"))
        let end = f.scalar("frequencymax", f.scalar("maxfreqrange", 1))
        let factor = max(start, end) > 1 ? 1.0 : 63.0
        let first = Int((start * factor).clamped(to: 0...63))
        let last = max(first, Int((end * factor).clamped(to: 0...63)))
        var sum = 0.0
        for i in first...last {
            sum += ((Double(spectrum[i]) + Double(spectrum[i + 64])) / 2).clamped(to: 0...1)
        }
        let mean = sum / Double(last - first + 1)
        let level = pow(mean, f.scalar("audioexponent", 1).clamped(to: 0.01...8))
        let bounds = f.values["audiobounds"] ?? Vector(0,1,0,0)
        return ((bounds.x + (bounds.y - bounds.x) * level) * f.scalar("audioamount", 1)).clamped(to: 0...8)
    }

    func filter(_ input: CIImage, frame f: WorkshopFrame, map: CIImage?, spectrum: [Float]) throws -> CIImage {
        let b = f.rect, w = Double(b.width), h = Double(b.height)
        let audio = try audioLevel(spectrum, frame: f)
        switch kind {
        case .wavegfx, .sinewave:
            return try waves(input, f, audio: audio)
        case .tintwave:
            guard let tintRamp else { throw SceneDrawingError.invalid("tint hue ramp") }
            let phase = (f.scalar("speedx") * f.time).truncatingRemainder(dividingBy: 1)
            let span = f.scalar("length", 1).clamped(to: 0.01...16)
            let transform = CGAffineTransform(translationX: b.minX + w * span * phase, y: b.minY)
                .scaledBy(x: w * span / tintRamp.extent.width, y: h)
            var wave = tintRamp.applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: transform])
            if flags["HUEMODE"] == 1 {
                wave = wave.transformed(by: CGAffineTransform(translationX: b.midX, y: b.midY)
                    .rotated(by: .pi / 2).scaledBy(x: h / w, y: w / h).translatedBy(x: -b.midX, y: -b.midY))
            }
            let mode = f.scalar("colormode") == 0 ? "CIMultiplyBlendMode" : "CIColorBlendMode"
            let tinted = wave.cropped(to: b).applyingFilter(mode, parameters: [kCIInputBackgroundImageKey: input])
            return tinted.tint(.white * f.scalar("brightness", 1), alpha: 1)
                .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: input])
        case .dotmatrixmobilefix:
            guard let map else { throw SceneDrawingError.invalid("dot pattern") }
            let size = f.scalar("scale", 4).clamped(to: 1...128)
            let drift = f.values["movement"] ?? .zero, scroll = f.values["noisemovement"] ?? .zero
            func shift(_ speed: Double) -> Double { (f.time * speed).truncatingRemainder(dividingBy: 512) }
            let origin = CIVector(x: b.midX + shift(drift.x), y: b.midY - shift(drift.y))
            let texture = f.tile(map, scale: 1, shift: CGPoint(x: shift(scroll.x), y: -shift(scroll.y)))
            var source = f.mix(texture, over: input, amount: f.factor("mapinfluence", 0))
            if f.scalar("mouseinfluence") != 0 {
                let cursor = CIVector(x: b.minX + w * f.pointer.x, y: b.maxY - h * f.pointer.y)
                source = source.applyingFilter("CIBumpDistortion", parameters: [
                    kCIInputCenterKey: cursor, kCIInputRadiusKey: f.scalar("mouseradius", 32).clamped(to: 1...1024),
                    kCIInputScaleKey: f.scalar("mouseinfluence").clamped(to: -1...1)
                ])
            }
            let dots = source.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: f.scalar("defaultcirclesize").clamped(to: -1...1)
            ]).applyingFilter("CIDotScreen", parameters: [
                kCIInputCenterKey: origin, kCIInputAngleKey: f.scalar("rotate"),
                kCIInputWidthKey: size, "inputSharpness": 1 - f.factor("smoothing", 0)
            ]).tint(f.values["color"] ?? .white, alpha: 1)
            let blend = flags["BLENDMODE"] == 6
                ? dots.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: input]) : dots
            return f.mix(blend, over: input, amount: f.factor("alpha"))
        case .hueshift, .shifthue:
            let phase = (f.time * f.scalar("speed") + audio).truncatingRemainder(dividingBy: 1)
            return input.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: phase * 2 * .pi])
        case .contrastbasedsharpness:
            let radius = f.scalar("smoothness", 2).clamped(to: 0.1...32)
            let smooth = f.scalar("contrastsmoothness", 25).clamped(to: 1...100)
            let gain = (f.scalar("sharpnessstrength", 10) / smooth).clamped(to: 0...4)
            let result = input.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: radius, kCIInputIntensityKey: gain * f.scalar("maxcontrast", 1).clamped(to: 0...2)
            ]).cropped(to: b)
            let mixed = f.mix(result, over: input, amount: f.factor("overalleffectpower"))
            guard let map else { return mixed }
            let grain = f.tile(map, scale: 1).applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: mixed])
            return f.mix(grain, over: mixed, amount: f.factor("noisealpha", 0))
        case .crtscanline, .crtscreen:
            guard let map else { throw SceneDrawingError.invalid("scanline noise") }
            let offset = (f.time * f.scalar("scanlinespeed")).truncatingRemainder(dividingBy: 128)
            let grain = f.tile(map, scale: f.scalar("noisescale", 0.3) * 4,
                               shift: CGPoint(x: floor(offset * 3), y: floor(offset * 7)))
            let texture = grain.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: input])
            var image = f.mix(texture, over: input, amount: f.factor("noiseintensity", 0))
            let amount = f.factor("scanlineintensity", 0)
            if amount > 0 {
                guard let bars = CIFilter(name: "CIStripesGenerator", parameters: [
                    kCIInputCenterKey: CIVector(x: offset, y: 0), "inputColor0": CIColor.white,
                    "inputColor1": CIColor.black, "inputWidth": f.scalar("scanlinesize", 2).clamped(to: 0.5...64),
                    "inputSharpness": 0.4
                ])?.outputImage else { throw SceneDrawingError.unsupported("scan lines") }
                let shade = image.tint(.white * (1 - amount), alpha: 1)
                image = f.mix(shade, over: image, mask: bars.transformed(by: CGAffineTransform(rotationAngle: .pi / 2)))
            }
            return image.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: f.scalar("vignetteintensity").clamped(to: 0...3), kCIInputRadiusKey: 1
            ])
        case .edgedetection:
            let edges = input.clampedToExtent().applyingFilter("CIEdges", parameters: [
                kCIInputIntensityKey: f.scalar("detectmultiply", 1).clamped(to: 0...16)
            ]).cropped(to: b)
            let threshold = f.scalar("detectthreshold").clamped(to: 0...16)
            let matte = edges.applyingFilter("CIColorMatrix", parameters: [
                "inputBiasVector": CIVector(x: -threshold, y: -threshold, z: -threshold, w: 0)
            ]).applyingFilter("CIColorClamp").applyingFilter("CIMorphologyMaximum", parameters: [
                kCIInputRadiusKey: f.scalar("size", 1).clamped(to: 0...16)
            ])
            let outline = f.mix(CIImage(color: f.color("outlinecolor")),
                                over: CIImage(color: f.color("outlinecolorbg", .zero)), mask: matte)
            return f.mix(outline.tint(.white * f.scalar("brightness", 1), alpha: 1), over: input, amount: f.factor("alpha"))
        case .spectralglow:
            guard audio > 0 else { return input }
            let size = f.values["fixedsize"] ?? .white
            let radius = max(1, min(w, h) * f.factor("radius", 0.1))
            let power = f.scalar("suppression", 1).clamped(to: 0.1...16)
            let alpha = pow(audio, power) * f.scalar("brightness", 1)
            guard let glow = CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: CIVector(x: b.midX, y: b.midY), "inputRadius0": 0, "inputRadius1": radius,
                "inputColor0": f.color("color", alpha: alpha), "inputColor1": f.color("color", alpha: 0)
            ])?.outputImage else { throw SceneDrawingError.unsupported("spectrum glow") }
            let stretch = CGAffineTransform(translationX: b.midX, y: b.midY)
                .scaledBy(x: size.x == 0 ? 8 : 1, y: size.y == 0 ? 8 : 1).translatedBy(x: -b.midX, y: -b.midY)
            return glow.transformed(by: stretch).cropped(to: b).applyingFilter("CIScreenBlendMode", parameters: [
                kCIInputBackgroundImageKey: input
            ])
        case .channeloffset:
            let drift = (Double(f.pointer.x) - 0.5) * f.scalar("pointerspeed")
            let wave = 1 + audio + 0.5 * sin(f.time * f.scalar("speed") * 2 * .pi)
            let channels = ["redchanneloffset", "greenchanneloffset", "bluechanneloffset"]
            let colors = [Vector(1,0,0,0), Vector(0,1,0,0), Vector(0,0,1,0)]
            let parts = zip(channels, colors).map { field, tint in
                let dx = (f.scalar(field) * wave + drift).clamped(to: -1...1) * w
                return input.clampedToExtent().transformed(by: CGAffineTransform(translationX: dx, y: 0)).tint(tint, alpha: 1)
            }
            let image = parts.dropFirst().reduce(parts[0]) { $0.applyingFilter("CIMaximumCompositing", parameters: [
                kCIInputBackgroundImageKey: $1
            ]) }
            return f.mix(image, over: input, amount: f.factor("alpha"))
        case .nitro:
            guard let map else { throw SceneDrawingError.invalid("flow texture") }
            let speed = f.values["speed"] ?? Vector(-0.1,0.7,0.1,-0.5)
            let scale = f.values["scale"] ?? Vector(1,2,0,0)
            func layer(_ x: Double, _ y: Double) -> CIImage {
                let shift = CGAffineTransform(translationX: (f.time * x).truncatingRemainder(dividingBy: 1) * w,
                                             y: (f.time * y).truncatingRemainder(dividingBy: 1) * h)
                    .scaledBy(x: 1 / abs(scale.x).clamped(to: 0.01...64), y: 1 / abs(scale.y).clamped(to: 0.01...64))
                return f.fit(map).applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: shift]).cropped(to: b)
            }
            let noise = layer(speed.x, speed.y).applyingFilter("CIMultiplyCompositing", parameters: [
                kCIInputBackgroundImageKey: layer(speed.z, speed.w)
            ])
            let bounds = f.values["bounds"] ?? Vector(0,1,0,0)
            let contrast = (1 + f.factor("smoothness", 0) * 2) / abs(bounds.y - bounds.x).clamped(to: 0.1...1)
            let field = noise.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: contrast, kCIInputBrightnessKey: 0.5 - (bounds.x + bounds.y) * 0.5
            ]).applyingFilter("CIColorClamp")
            let fire = f.mix(CIImage(color: f.color("colorend")), over: CIImage(color: f.color("colorstart", .zero)), mask: field)
            let result = fire.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: input])
            // The procedural field is opaque. Keep the input silhouette
            // through the color pass unless the material requests an alpha write.
            let colored = (flags["WRITEALPHA"] ?? 0) > 0 ? result
                : result.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: input])
            return f.mix(colored, over: input, amount: f.factor("multiply"))
        default: throw SceneDrawingError.invalid("filter type")
        }
    }

    func bloom(_ input: CIImage, frame f: WorkshopFrame, sourceMask: CIImage?) -> CIImage {
        let v = f.values
        if kind == .layeredblur {
            let scale = v["scale"] ?? .white, offset = v["compositeoffset"] ?? .zero
            let blur = input.clampedToExtent().applyingGaussianBlur(sigma: max(abs(scale.x),abs(scale.y)).clamped(to: 0...64))
                .cropped(to: f.rect).transformed(by: CGAffineTransform(translationX: offset.x.clamped(to: -512...512),
                                                                     y: -offset.y.clamped(to: -512...512)))
            let layer = blur.tint(v["compositecolor"] ?? .white, alpha: f.factor("compositealpha"))
            return layer.composited(over: input)
        }
        let threshold = f.scalar("threshold").clamped(to: 0...4)
        let strength = f.scalar("strength", 1).clamped(to: 0...4) * f.factor("opacity")
        guard strength > 0 else { return input }
        let pyramid = kind == .pyramidbloom
        let gamma = f.scalar("gamma", 1).clamped(to: 0.1...6)
        let radius = f.scalar("radius", 3).clamped(to: 0...16)
        var highlights: CIImage
        if pyramid {
            guard radius > 0 else { return input }
            // The light map averages each 2x2 cell before thresholding.
            highlights = input.clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
                .applyingFilter("CIColorMatrix", parameters: [
                "inputBiasVector": CIVector(x: -threshold, y: -threshold, z: -threshold, w: 0)
            ]).applyingFilter("CIColorClamp")
        } else {
            // The single-level light map gates the source channels. Subtracting
            // the threshold as well would almost erase bright, high-gamma lights.
            let gate = input.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 128, kCIInputBrightnessKey: 128 * (0.5 - threshold)
            ]).applyingFilter("CIColorClamp")
            highlights = input.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: gate])
        }
        highlights = highlights.applyingFilter("CIGammaAdjust", parameters: ["inputPower": gamma])
        // Mask the highlights before blurring. The separate output mask in
        // apply() controls how far the resulting light can spread.
        if let sourceMask {
            let mask = f.fit(sourceMask)
            highlights = f.mix(highlights, over: CIImage(color: .clear),
                               mask: pyramid ? mask.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5)) : mask)
        }
        let tint = v["tint"] ?? .white
        let lit: CIImage
        if pyramid {
            // The four reductions form one cascade. Each five-tap pass
            // contributes 2 * (3r)^2 variance per axis. Resampling adds
            // roughly 21 px of spread, measured with isolated white bars.
            let sigma = sqrt(21 * 21 + 72 * radius * radius)
            let halo = highlights.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
                .applyingGaussianBlur(sigma: sigma / 4)
                .transformed(by: CGAffineTransform(scaleX: 4, y: 4))
                .cropped(to: f.rect).tint(tint * (strength * radius / 2), alpha: 1)
            lit = halo.applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: input])
        } else {
            let halo = highlights.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
                .applyingGaussianBlur(sigma: radius / 2)
                .transformed(by: CGAffineTransform(scaleX: 4, y: 4))
                .cropped(to: f.rect).tint(tint * (strength * f.factor("damping")), alpha: 1)
            lit = halo.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: input])
        }
        // Bloom on a cutout must not grow the layer's silhouette or turn its
        // transparent padding into a dark fringe over the background.
        return lit.applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: input])
    }
}
