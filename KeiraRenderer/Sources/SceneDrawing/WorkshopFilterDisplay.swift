// SPDX-License-Identifier: MIT

import CoreImage

extension WorkshopFilter {
    func display(_ input: CIImage, _ f: WorkshopFrame) throws -> CIImage {
        let b = f.rect
        let t = f.time * f.scalar("frequency", 1) + f.scalar("flickeroffset")
        let flicker = f.factor("flickerstrength", 0) * sin(t) * (1 + f.factor("flickeramount", 0) * sin(1.7 * t))
        let width = max(0.25, f.scalar("resolution", 1).clamped(to: 0.05...1))
        let reduced = input.transformed(by: CGAffineTransform(scaleX: width, y: width))
        var image = f.fit(reduced).applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: f.scalar("saturation", 1).clamped(to: 0...4)
        ]).tint(.white * (f.scalar("brightness", 1) + flicker), alpha: 1)
        if flags["CURVEIMAGE"] == 1 {
            image = image.clampedToExtent().applyingFilter("CIBumpDistortion", parameters: [
                kCIInputCenterKey: CIVector(x: b.midX, y: b.midY),
                kCIInputRadiusKey: hypot(b.width, b.height), kCIInputScaleKey: f.factor("curvature") * 0.35
            ]).cropped(to: b)
        }
        let bleed = f.scalar("lightbleed").clamped(to: 0...16)
        if bleed > 0 {
            image = image.clampedToExtent().applyingFilter("CIBloom", parameters: [
                kCIInputRadiusKey: bleed, kCIInputIntensityKey: min(0.5, bleed / 16)
            ]).cropped(to: b)
        }
        var controls = f.values
        controls["scanlineintensity"] = f.values["scanlinestrength"] ?? .zero
        controls["scanlinesize"] = Vector(repeating: 0.5 / f.scalar("scanlinecount", 0.25).clamped(to: 0.02...1))
        controls["scanlinespeed"] = Vector(repeating: f.scalar("frequency", 1))
        let settings = WorkshopFrame(rect: b, values: controls, time: f.time, pointer: f.pointer)
        let scan = try filter(image, frame: settings, map: noise, spectrum: [])
        let combined = f.mix(scan, over: image, amount: f.factor("maskopacity"))
        return f.mix(combined, over: input, amount: f.factor("opacity"))
    }

    func glitch(_ input: CIImage, _ f: WorkshopFrame) throws -> CIImage {
        let opacity = f.factor("opacity")
        guard opacity > 0 else { return input }
        guard let noise else { throw SceneDrawingError.invalid("glitch texture") }
        let t = f.time * f.scalar("speed", 1)
        let bounce = CGAffineTransform(translationX: f.scalar("bouncex").clamped(to: -1...1) * f.rect.width * sin(t),
                                       y: f.scalar("bouncey").clamped(to: -1...1) * f.rect.height * cos(t))
        var image = input.clampedToExtent().transformed(by: bounce)
        for index in 1...2 {
            let amount = f.scalar("fault\(index)multiplier") + f.scalar("warp") * 0.5
            if amount == 0 { continue }
            let count = f.scalar("fault\(index)scale", 100).clamped(to: 1...1024)
            let field = noise.applyingFilter("CIAffineTile", parameters: [
                kCIInputTransformKey: CGAffineTransform(translationX: 0, y: t.truncatingRemainder(dividingBy: 512))
                    .scaledBy(x: f.rect.width, y: f.rect.height / count)
            ]).applyingFilter("CIColorMatrix", parameters: [
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0.5)
            ])
            image = image.applyingFilter("CIDisplacementDistortion", parameters: [
                "inputDisplacementImage": field, kCIInputScaleKey: (amount * f.rect.width).clamped(to: -256...256)
            ])
        }
        let step = floor(f.time * f.scalar("noisespeed")).truncatingRemainder(dividingBy: 128)
        let grain = f.tile(noise, scale: 1, shift: CGPoint(x: step, y: -step))
        let overlay = grain.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        image = f.mix(overlay, over: image, amount: f.factor("noiseopacity", 0))
        let dx = f.scalar("cainterlacex").clamped(to: -1...1) * f.rect.width
        let dy = f.scalar("cainterlacey").clamped(to: -1...1) * f.rect.height
        if dx != 0 || dy != 0 {
            image = channels(image) { index in
                let delta = Double(index - 1)
                return CGAffineTransform(translationX: delta * dx, y: delta * dy)
            }
        }
        return f.mix(image.cropped(to: f.rect), over: input, amount: opacity)
    }

    private func channels(_ input: CIImage, shift: (Int) -> CGAffineTransform) -> CIImage {
        let colors = [Vector(1,0,0,0), Vector(0,1,0,0), Vector(0,0,1,0)]
        let parts = colors.enumerated().map { input.transformed(by: shift($0.offset)).tint($0.element, alpha: 1) }
        return parts.dropFirst().reduce(parts[0]) {
            $0.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $1])
        }
    }

    func lensDistortion(_ input: CIImage, _ f: WorkshopFrame) -> CIImage {
        let b = f.rect, center = f.values["center"] ?? Vector(repeating: 0.5)
        let x = b.minX + center.x.clamped(to: -1...2) * b.width
        let y = b.maxY - center.y.clamped(to: -1...2) * b.height
        let ratio = abs(f.scalar("ratio", 1)).clamped(to: 0.05...16)
        let aspect = CGAffineTransform(translationX: x, y: y).scaledBy(x: 1 / ratio, y: 1)
            .translatedBy(x: -x, y: -y)
        var image = input.clampedToExtent().transformed(by: aspect)
        for i in 1...2 {
            let amount = f.scalar("distorsion\(i)") / f.scalar("focuslength", 1).clamped(to: 0.05...16)
            if amount == 0 { continue }
            let radius = hypot(b.width, b.height) * f.scalar("size", 1).clamped(to: 0.01...4) / Double(i)
            image = image.applyingFilter("CIBumpDistortion", parameters: [
                kCIInputCenterKey: CIVector(x: x, y: y), kCIInputRadiusKey: radius,
                kCIInputScaleKey: amount.clamped(to: -1...1)
            ])
        }
        image = image.transformed(by: aspect.inverted())
        let zoom = f.scalar("zoom", 1).clamped(to: 0.05...16)
        let aberration = f.scalar("chromaticaberration").clamped(to: -1...1)
        image = channels(image) { index in
            let scale = zoom * (1 + Double(index - 1) * aberration * 0.1)
            return CGAffineTransform(translationX: x, y: y).scaledBy(x: scale, y: scale).translatedBy(x: -x, y: -y)
        }
        return f.mix(image, over: input, amount: f.factor("general"))
    }

    /// Sample a bounded filmic shoulder and toe at the five Core Image tone
    /// curve control points. Normalize to the authored scene white level.
    func toneMap(_ input: CIImage, _ f: WorkshopFrame) -> CIImage {
        let shoulder = f.scalar("shoulderstrength", 0.15).clamped(to: 0...8)
        let linear = f.scalar("linearstrength", 0.5).clamped(to: 0.001...8)
        let angle = f.scalar("linearangle", 0.1).clamped(to: 0...8)
        let toe = f.scalar("toestrength", 0.2).clamped(to: 0.001...8)
        let bias = f.scalar("toenumerator", 0.02).clamped(to: 0...8)
        let floor = f.scalar("toedenominator", 0.3).clamped(to: 0.001...8)
        let gamma = f.scalar("initialdisplaygamma", 1).clamped(to: 0.1...16)
            / f.scalar("correcteddisplaygamma", 1).clamped(to: 0.1...16)
        let exposure = f.scalar("exposureadjustment", 1).clamped(to: 0...32)
        func curve(_ x: Double) -> Double {
            let top = x * (shoulder * x + linear * angle) + toe * bias
            return max(0, top / (x * (shoulder * x + linear) + toe * floor) - bias / floor)
        }
        let white = max(0.001, curve(f.scalar("whiteleveladjustment", 1).clamped(to: 0.01...64)))
        var points = [String: Any]()
        for i in 0...4 {
            let x = Double(i) / 4
            let y = pow(min(1, curve(x * exposure) / white), gamma)
            points["inputPoint\(i)"] = CIVector(x: x, y: y)
        }
        var image = input.applyingFilter("CIToneCurve", parameters: points).applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: f.scalar("luminancesaturation", 1).clamped(to: 0...4)
        ])
        if let mode = flags["BLENDMODE"], mode == 6 || mode == 11 {
            image = image.applyingFilter(mode == 6 ? "CIScreenBlendMode" : "CIOverlayBlendMode",
                                         parameters: [kCIInputBackgroundImageKey: input])
        }
        return f.mix(image, over: input, amount: f.factor("opacity"))
    }
}
