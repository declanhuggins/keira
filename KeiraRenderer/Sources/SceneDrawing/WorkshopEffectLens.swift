// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput

/// Fixed host operations. A depth map controls the defocus, while the
/// flare samples a grain texture in its own optical coordinate system.
struct WorkshopLens {
    private let flare: Bool
    private let optics: SurfaceRenderer?
    private let depthRenderer: SurfaceRenderer?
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
        optics = flare ? try resources.surfaceRenderer() : nil
        if flare {
            guard raw.count <= 2, values["Position offset"] != nil else { throw SceneDrawingError.invalid("sun flare") }
            inputs = try [
                scalar("Opacity", 1), bindings.track(values, "Color", .white, count: 3),
                bindings.track(values, "Position offset", .zero, count: 2), scalar("Sun Scale", 32),
                scalar("pointerspeed", 1), scalar("speed", 0.25), scalar("speed secondary", 0.125),
                scalar("rotationspeed", 1), scalar("angle", 0), scalar("Scale", 0.025),
                bindings.track(flags, "SUN", .zero), bindings.track(flags, "LENS", .zero),
                bindings.track(flags, "BLENDMODE", Vector(repeating: 31))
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
        if flare, maps[1] == nil {
            do { maps[1] = try resources.image("util/noise") }
            catch SceneInputError.missing { /* Local procedural grain. */ }
        }
        texture = maps[1]
        secondary = maps[2]
        // A missing mask means full defocus. Keep the highlight response of
        // the seven-pass chain even when the entire layer is out of focus.
        let preciseDepth = !flare && (flags["PRECISE"] as? Int) == 1 && secondary == nil
        depthRenderer = preciseDepth ? try resources.surfaceRenderer() : nil
    }

    func apply(to input: CIImage, time: Double, pointer: CGPoint, canvasScale: Double,
               artworkSize: CGSize? = nil, viewportHeight: Double? = nil) throws -> CIImage {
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
        let height = artworkSize?.height ?? (box.height / canvasScale)
        if let optics {
            return try sun(input, renderer: optics, time: time, pointer: pointer, controls: controls, height: height)
        } else if let depthRenderer, box.origin == .zero, box == box.integral,
                  box.width >= 4, box.height >= 4 {
            let aperture = controls[1].x.clamped(to: 0...4)
            guard aperture > 0.01 else { return input }
            // The depth kernel measures its circle of confusion in output
            // pixels even when filtering a full-resolution source layer.
            let screen = viewportHeight ?? height
            guard screen.isFinite, screen > 0 else { throw SceneDrawingError.budget("lens viewport") }
            let ratio = (box.height / screen).clamped(to: 0...16)
            let mask = texture?.frame(at: time)
            let immutable: UInt32 = texture?.isAnimated == false ? 1 : 0
            var u = [SIMD4<Float>](repeating: .zero, count: 12)
            u[0] = [44, 0, 1, mask == nil ? 0 : 1]
            u[1] = [Float(aperture), Float(controls[2].x.clamped(to: 0.5...5)),
                    Float(controls[3].x.clamped(to: 0...1)), Float(opacity)]
            u[2] = [Float(ratio / box.width), Float(ratio / box.height), 0, 0]
            let reduced = CGSize(width: floor(box.width / 4), height: floor(box.height / 4))
            let transform = CGAffineTransform(scaleX: reduced.width / box.width, y: reduced.height / box.height)
            let small = input.clampedToExtent().transformed(by: transform, highQualityDownsample: true)
                .cropped(to: CGRect(origin: .zero, size: reduced))
            let light = try depthRenderer.apply([small, mask, nil, nil], uniforms: u,
                                                immutableMaps: immutable)
            u[0].x = 45
            return try depthRenderer.apply([input, mask, light, nil], uniforms: u,
                                           immutableMaps: immutable)
        } else {
            // Project layers read the rendered canvas. Convert the authored
            // radius to those pixels before enforcing the filter budget.
            let radius = (controls[1].x * radiusScale * box.height / height).clamped(to: 0...32)
            guard radius > 0.01 else { return input }
            let power = controls[2].x.clamped(to: 0.5...5)
            var source = input.clampedToExtent()
            if power != 1 { source = source.applyingFilter("CIGammaAdjust", parameters: ["inputPower": power]) }
            // Both authored chains downsample the defocused image. Integrate
            // highlights first, keeping the sharp image and masks at full size.
            // Avoid shrinking the kernel below two pixels at small apertures.
            let step = min(4, max(1, floor(radius / 2)))
            if step > 1 {
                source = source.transformed(by: .init(scaleX: 1 / step, y: 1 / step), highQualityDownsample: true)
            }
            var image = source.applyingFilter("CIBokehBlur", parameters: [
                kCIInputRadiusKey: radius / step, "inputRingAmount": controls[3].x.clamped(to: 0...2) * 0.15,
                "inputRingSize": 0.25, "inputSoftness": 0.7
            ])
            if step > 1 { image = image.transformed(by: .init(scaleX: step, y: step)) }
            image = image.cropped(to: box)
            if power != 1 { image = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / power]) }
            result = image
        }
        var weight = CIImage(color: CIColor(red: opacity, green: opacity, blue: opacity)).cropped(to: box)
        for map in [texture, secondary].compactMap({ $0 }) {
            let frame = map.frame(at: time)
            let transform = CGAffineTransform(translationX: box.minX, y: box.minY)
                .scaledBy(x: box.width / frame.extent.width, y: box.height / frame.extent.height)
            let matte = frame.transformed(by: transform).cropped(to: box)
            weight = weight.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: matte])
        }
        return result.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputMaskImageKey: weight, kCIInputBackgroundImageKey: input
        ]).cropped(to: box)
    }

    private func sun(_ input: CIImage, renderer: SurfaceRenderer, time: Double,
                     pointer: CGPoint, controls v: [Vector], height: Double) throws -> CIImage {
        let clock = time.truncatingRemainder(dividingBy: 432_000)
        func phase(_ i: Int) -> Double { clock * v[i].x.clamped(to: -16...16) }
        let spin = phase(7)
        let beat = sin(phase(5)) * cos(phase(6))
        let gain = v[4].x.clamped(to: -4...4)
        let x = 0.5 * (cos(spin) + sin(spin)) + beat + 2 * gain * pointer.x
        let y = 0.5 * (cos(spin) - sin(spin)) + beat + gain * (pointer.x + pointer.y)
        let angle = v[8].x
        // Rotate the moving optical axis around its rest position. With
        // zero angle, motion affects the ghosts but the solar disc stays put.
        let dx = v[2].x + (x - 0.5) * cos(angle) + (y - 0.5) * sin(angle)
        let dy = v[2].y + (y - 0.5) * cos(angle) - (x - 0.5) * sin(angle)
        let noise = texture?.frame(at: time)
        var u = [SIMD4<Float>](repeating: .zero, count: 12)
        u[0] = [32, 0, 1, 0]
        u[1] = SIMD4<Float>(Vector(x, y, dx, dy))
        let unit = 100 / (height * abs(v[9].x).clamped(to: 0.0001...16))
        u[2] = [Float(unit), Float(v[3].x.clamped(to: 0...1024)),
                v[10].x == 0 ? 1 : 0.01, v[11].x == 0 ? 1 : 0]
        u[3] = SIMD4<Float>(v[1])
        u[4] = [Float(v[0].x.clamped(to: 0...1)), Float(v[12].x.clamped(to: 0...32)),
                noise == nil ? 0 : 1, 0]
        return try renderer.apply([input, nil, noise, nil], uniforms: u,
                                  immutableMaps: texture?.isAnimated == false ? 2 : 0)
    }
}
