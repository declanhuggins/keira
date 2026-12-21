// SPDX-License-Identifier: MIT

import CoreImage

/// Fixed Core Image lens operations. A depth map controls the blur mix.
/// Flare offsets are normalized to layer coordinates and use host input.
struct WorkshopLens {
    private let flare: Bool
    private let radiusScale: Double
    private let inputs: [Track]
    private let texture: Texture?
    private let secondary: Texture?

    var isStatic: Bool {
        guard inputs.allSatisfy(\.isConstant), texture?.isAnimated != true, secondary?.isAnimated != true else {
            return false
        }
        return !flare || (4...7).allSatisfy { inputs[$0].at(0).x == 0 }
    }

    init(passes: [Object], bindings: Bindings, resources: SceneResources) throws {
        guard passes.count == 1, let values = passes[0]["constantshadervalues"] as? Object,
              let raw = (passes[0].present("textures") ?? []) as? [Any],
              let flags = (passes[0].present("combos") ?? Object()) as? Object,
              raw.count <= 3, values.count <= 64, flags.count <= 64 else {
            throw SceneDrawingError.invalid("lens effect")
        }
        try passes[0].rejectActive(["target", "bind", "command"])
        func scalar(_ key: String, _ fallback: Double) throws -> Track {
            try bindings.track(values, key, Vector(repeating: fallback))
        }
        flare = values["Sun Scale"] != nil
        // Effective radii in authored pixels for the seven-pass and
        // five-pass layouts, before downscaling a rendered project layer.
        radiusScale = (flags["PRECISE"] as? Int) == 1 ? 16 : 12
        if flare {
            guard raw.count <= 2, values["Position offset"] != nil else { throw SceneDrawingError.invalid("sun flare") }
            inputs = try [
                scalar("Opacity", 1), bindings.track(values, "Color", .white, count: 3),
                bindings.track(values, "Position offset", .zero, count: 2), scalar("Sun Scale", 32),
                scalar("pointerspeed", 0), scalar("speed", 0), scalar("speed secondary", 0),
                scalar("rotationspeed", 0), scalar("angle", 0), scalar("Scale", 0.025),
                bindings.track(flags, "SUN", .white), bindings.track(flags, "LENS", .white)
            ]
        } else {
            guard values["Aperture"] != nil else { throw SceneDrawingError.invalid("depth of field") }
            inputs = try [scalar("Opacity", 1), scalar("Aperture", 1), scalar("Gamma", 1), scalar("Highlights", 1)]
        }
        var maps = [Int: Texture]()
        for (i, entry) in raw.enumerated() {
            if entry is NSNull || entry as? String == "" { continue }
            guard i > 0, let name = entry as? String, !name.lowercased().hasPrefix("_rt_") else {
                throw SceneDrawingError.unsupported("lens sampler")
            }
            maps[i] = try resources.image(name)
        }
        texture = maps[1]
        secondary = maps[2]
    }

    func apply(to input: CIImage, time: Double, pointer: CGPoint, canvasScale: Double) throws -> CIImage {
        let box = input.extent
        guard (1...16_384).contains(box.width), (1...16_384).contains(box.height),
              box.width * box.height <= 16_777_216, box.minX.isFinite, box.minY.isFinite,
              time.isFinite, pointer.x.isFinite, pointer.y.isFinite, canvasScale.isFinite, canvasScale > 0 else {
            throw SceneDrawingError.budget("lens dimensions")
        }
        let controls = inputs.map { $0.at(time) }
        let opacity = controls[0].x.clamped(to: 0...1)
        guard opacity > 0 else { return input }
        let result: CIImage
        if flare {
            result = try sun(input, time: time, pointer: pointer, controls: controls)
        } else {
            // Project layers read the rendered canvas. Convert the authored
            // radius to those pixels before enforcing the filter budget.
            let radius = (controls[1].x * radiusScale * canvasScale).clamped(to: 0...32)
            guard radius > 0.01 else { return input }
            let power = controls[2].x.clamped(to: 0.5...5)
            var source = input.clampedToExtent()
            if power != 1 { source = source.applyingFilter("CIGammaAdjust", parameters: ["inputPower": power]) }
            var image = source.applyingFilter("CIBokehBlur", parameters: [
                kCIInputRadiusKey: radius, "inputRingAmount": controls[3].x.clamped(to: 0...2) * 0.15,
                "inputRingSize": 0.25, "inputSoftness": 0.7
            ]).cropped(to: box)
            if power != 1 { image = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / power]) }
            result = image
        }
        var weight = CIImage(color: CIColor(red: opacity, green: opacity, blue: opacity)).cropped(to: box)
        for map in [texture, secondary].compactMap({ $0 }) {
            let frame = map.frame(at: time)
            let transform = CGAffineTransform(translationX: box.minX, y: box.minY)
                .scaledBy(x: box.width / frame.extent.width, y: box.height / frame.extent.height)
            var matte = frame.transformed(by: transform).cropped(to: box)
            if flare {
                matte = matte.tint(.white * 0.3, alpha: 1).applyingFilter("CIColorMatrix", parameters: [
                    "inputBiasVector": CIVector(x: 0.7, y: 0.7, z: 0.7, w: 0)
                ])
            }
            weight = weight.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: matte])
        }
        return result.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputMaskImageKey: weight, kCIInputBackgroundImageKey: input
        ]).cropped(to: box)
    }

    private func sun(_ input: CIImage, time: Double, pointer: CGPoint, controls v: [Vector]) throws -> CIImage {
        let box = input.extent
        let time = time.truncatingRemainder(dividingBy: 432_000)
        let tint = v[1]
        func color(_ alpha: Double) -> CIColor {
            CIColor(red: tint.x.clamped(to: 0...1), green: tint.y.clamped(to: 0...1),
                    blue: tint.z.clamped(to: 0...1), alpha: alpha)
        }
        let travel = v[4].x.clamped(to: -4...4)
        // The offset translates the optical field, so a positive X moves
        // the light left. Both axes are measured in half-heights.
        let dx = (-v[2].x * 0.5 * box.height / box.width + (pointer.x - 0.5) * travel).clamped(to: -2...2) * box.width
        let dy = (v[2].y * 0.5 + (0.5 - pointer.y) * travel).clamped(to: -2...2) * box.height
        let x = box.midX + dx, y = box.midY + dy
        let radius = (min(box.width, box.height) * abs(v[9].x) * abs(v[3].x) / 32).clamped(to: 1...256)
        var foreground = CIImage(color: .clear).cropped(to: box)
        if v[10].x != 0 {
            let angle = (v[8].x + time * v[7].x).truncatingRemainder(dividingBy: 2 * .pi)
            let turn = CGAffineTransform(translationX: x, y: y).rotated(by: angle).translatedBy(x: -x, y: -y)
            guard let rays = CIFilter(name: "CISunbeamsGenerator", parameters: [
                "inputCenter": CIVector(x: x, y: y), "inputColor": color(1), "inputSunRadius": radius,
                "inputMaxStriationRadius": min(radius * 8, 1024), "inputStriationStrength": 0.15,
                "inputStriationContrast": 1.5, "inputTime": (time * v[5].x).truncatingRemainder(dividingBy: 1)
            ])?.outputImage else { throw SceneDrawingError.unsupported("sun rays") }
            // The generator emits striations well beyond the configured
            // radius. Fade their coverage to zero before the screen blend.
            guard let falloff = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: x, y: y), "inputRadius0": radius,
                "inputRadius1": min(radius * 8, 1024), "inputColor0": CIColor.white, "inputColor1": CIColor.black
            ])?.outputImage else { throw SceneDrawingError.unsupported("sun falloff") }
            foreground = rays.transformed(by: turn).applyingFilter("CIBlendWithMask", parameters: [
                kCIInputMaskImageKey: falloff, kCIInputBackgroundImageKey: foreground
            ]).cropped(to: box)
        }
        if v[11].x != 0 {
            let phase = time * v[6].x
            for (i, location) in [-0.85, -0.35, 0.35].enumerated() {
                let scale = location + 0.03 * sin(phase + Double(i))
                guard let ghost = CIFilter(name: "CIRadialGradient", parameters: [
                    "inputCenter": CIVector(x: box.midX + dx * scale, y: box.midY + dy * scale),
                    "inputRadius0": 0, "inputRadius1": radius * (1 + Double(i)),
                    "inputColor0": color(0.16), "inputColor1": color(0)
                ])?.outputImage else { throw SceneDrawingError.unsupported("lens glow") }
                foreground = ghost.cropped(to: box).composited(over: foreground)
            }
        }
        return foreground.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: input])
            .cropped(to: box)
    }
}
