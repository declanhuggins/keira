// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput

/// Explicit, fixed image operations shared by stock and packaged effects.
/// Sampler roles are determined by the operation, never by an authored graph.
struct WorkshopFilter {
    enum Kind: String, CaseIterable {
        case transform, skew, irismovement, swing, cursorripple, refraction, periodicshake
        case crtscanline, contrastbasedsharpness, shifthue, hueshift, edgedetection, nitro
        case spectralglow, channeloffset, layeredblur, pyramidbloom, lightbloom
        case crtscreen, proceduralnoise, fadeout, distortionglitch, audioresponsiveoscilloscope, audioline
        case lensdistorsion, tonemapping, roundedmask, framebuilder, backgroundblend, cornersway
        case dotmatrixmobilefix, clippingmask, tintwave
        case scaledpixels, depthmap, wavegfx, sinewave
    }
    static let names = Set(Kind.allCases.map(\.rawValue))

    let kind: Kind
    let tracks: [String: Track]
    let flags: [String: Double]
    let mask: Texture?
    let map: Texture?
    let referenceID: Int?
    let ripple: WorkshopRipple?
    let lens: SurfaceRenderer?
    let noise: CIImage?
    let tintRamp: CIImage?
    var usesProjectedNoise: Bool { kind == .proceduralnoise && flags["PERSPSWITCH"] == 1 }
    var independentOfCanvas: Bool {
        ![.refraction, .backgroundblend, .clippingmask].contains(kind) && referenceID == nil
    }
    var usesSpectrum: Bool {
        [.spectralglow, .audioline, .audioresponsiveoscilloscope].contains(kind) || (flags["AUDIOPROCESSING"] ?? 0) != 0
    }

    var isStatic: Bool {
        guard tracks.values.allSatisfy(\.isConstant), !usesSpectrum,
              mask?.isAnimated != true, map?.isAnimated != true else { return false }
        switch kind {
        case .transform, .skew, .refraction, .edgedetection, .contrastbasedsharpness,
             .layeredblur, .pyramidbloom, .lightbloom, .roundedmask, .framebuilder, .lensdistorsion,
             .tonemapping, .scaledpixels: return true
        default: return false
        }
    }

    init(name: String, passes: [Object], bindings: Bindings, resources: SceneResources, layerID: Int? = nil) throws {
        guard let kind = Kind(rawValue: name) else { throw SceneDrawingError.unsupported("image filter") }
        self.kind = kind
        let count = kind == .cursorripple ? 3 : kind == .refraction ? 2 : 1
        guard passes.count == count else { throw SceneDrawingError.invalid("image filter pass layout") }
        var values = Object()
        var flags = [String: Double]()
        var textures = [Int: Texture]()
        var sourceID: Int?
        let samplerStage = count > 1 ? 1 : 0
        for (i, pass) in passes.enumerated() {
            try pass.rejectActive(["target", "bind", "command", "commands", "shader", "material"])
            guard let raw = (pass.present("constantshadervalues") ?? Object()) as? Object,
                  let options = (pass.present("combos") ?? Object()) as? Object,
                  let slots = (pass.present("textures") ?? []) as? [Any],
                  slots.count <= 4, raw.count <= 64, options.count <= 32 else {
                throw SceneDrawingError.invalid("image filter parameters")
            }
            for (key, value) in raw {
                guard key.utf8.count <= 128 else { throw SceneDrawingError.invalid("filter property") }
                let prefix = "ui_editor_properties_"
                let lower = key.lowercased()
                let suffix = lower.hasPrefix(prefix) ? String(lower.dropFirst(prefix.count)) : lower
                var field = suffix.replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
                if kind == .refraction && field == "ripplestrength" { field = "strength" }
                guard !field.isEmpty, values.updateValue(value, forKey: field) == nil else {
                    throw SceneDrawingError.invalid("duplicate filter property")
                }
            }
            for key in options.keys {
                guard key.utf8.count <= 64 else { throw SceneDrawingError.invalid("filter flag") }
                flags[key.uppercased()] = try bindings.scalar(options, key)
            }
            for (slot, item) in slots.enumerated() {
                if item is NSNull || item as? String == "" { continue }
                // The first pass names the already-composited scene. The
                // fixed refraction filter receives it through its canvas.
                if kind == .refraction, i == 0, slot == 1, item as? String == "_rt_FullFrameBuffer" {
                    continue
                }
                if kind == .cursorripple, i == 2, slot == 1, LayerEffect.isLocalSampler(item, layerID: layerID) {
                    continue
                }
                if slot == 3, kind == .proceduralnoise, let path = (item as? String)?.lowercased() {
                    let prefix = "_rt_imagelayercomposite_"
                    let parts = path.dropFirst(prefix.count).split(separator: "_", omittingEmptySubsequences: false)
                    guard path.hasPrefix(prefix), parts.count == 2, ["a","b"].contains(parts[1]),
                          let id = Int(parts[0]), id >= 0, String(id) == parts[0] else {
                        throw SceneDrawingError.invalid("noise layer reference")
                    }
                    sourceID = id
                    continue
                }
                guard let path = item as? String, i == samplerStage, (1...2).contains(slot),
                      !path.lowercased().hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("image filter sampler")
                }
                textures[slot] = try resources.image(path)
            }
        }

        referenceID = sourceID
        if kind == .nitro, textures[1] == nil, sourceID == nil {
            do { textures[1] = try resources.image("util/clouds_256") }
            catch SceneInputError.missing { } // Preserve procedural noise for standalone scenes.
        }
        let swapped = [.nitro, .contrastbasedsharpness, .dotmatrixmobilefix, .depthmap].contains(kind)
        // Stock refraction stores the normal in slot 1 and coverage in
        // slot 2. Older converted single-map layouts only populate slot 2.
        let mapFirst = swapped || (kind == .refraction && textures[1] != nil)
        mask = textures[mapFirst ? 2 : 1]
        map = textures[mapFirst ? 1 : 2]
        if map != nil, ![.refraction, .nitro, .periodicshake, .contrastbasedsharpness,
                          .dotmatrixmobilefix, .depthmap, .lightbloom].contains(kind) {
            throw SceneDrawingError.unsupported("image filter map")
        }
        if kind == .tintwave, flags["HUEMODE"] != 0 && flags["HUEMODE"] != 1 {
            throw SceneDrawingError.unsupported("tint hue mode")
        }
        self.flags = flags
        tintRamp = kind == .tintwave ? Self.hueRamp() : nil
        ripple = kind == .cursorripple
            ? try WorkshopRipple(renderer: resources.surfaceRenderer(), reflect: flags["REFLECTION"] != 0,
                                 shading: (flags["SHADING"] ?? 0) != 0) : nil
        noise = ([.crtscanline, .crtscreen, .proceduralnoise, .distortionglitch].contains(kind)
                 || (map == nil && [.nitro, .contrastbasedsharpness, .dotmatrixmobilefix].contains(kind)))
            ? Self.noiseImage() : nil
        var tracks = [String: Track]()
        for key in values.keys.sorted() {
            let width: Int
            switch key {
            case "color", "outlinecolor", "outlinecolorbg", "colorstart", "colorend", "compositecolor", "tint",
                 "colorhigh", "colorlow", "framecolor", "incolor", "outcolor", "fillcolor",
                 "shadingtinthigh", "shadingtintlow":
                width = 3
            case "center" where kind == .swing: width = 1
            case "speed" where kind == .nitro: width = 4
            case "scale" where [.audioresponsiveoscilloscope, .audioline, .dotmatrixmobilefix].contains(kind): width = 1
            case "cornerweights": width = 4
            case "point0", "point1", "bounds", "scale", "friction", "cursorscale", "cursorscalelimit",
                 "cursorscalemultiplier", "audiobounds", "fixedsize", "compositeoffset", "bordersize",
                 "point2", "point3", "thresholds", "position", "framealpha", "insidealpha", "outalpha",
                 "center", "blendoffset", "directionweights", "magnitude", "movement", "noisemovement": width = 2
            case "offset" where [.transform, .proceduralnoise, .sinewave].contains(kind): width = 2
            case "size" where kind == .framebuilder || kind == .roundedmask: width = 2
            default: width = 1
            }
            tracks[key] = try bindings.track(values, key, .zero, count: width)
        }
        self.tracks = tracks
        if kind == .swing {
            lens = try resources.surfaceRenderer()
        } else if kind == .lensdistorsion, Set(tracks.keys) == MetalWorkshopLens.fields {
            guard Set(flags.keys).isSubset(of: ["TYPE", "INVERT"]),
                  flags.values.allSatisfy({ $0 == 0 || $0 == 1 }) else {
                throw SceneDrawingError.unsupported("lens mode")
            }
            lens = try resources.surfaceRenderer()
        } else {
            lens = nil
        }
        if usesProjectedNoise || (kind == .nitro && map != nil) { _ = try resources.surfaceRenderer() }
    }

    func apply(to input: CIImage, time: Double, pointer: CGPoint, pointerActive: Bool = true,
               pointerDown: Bool = false, spectrum: [Float],
               canvas: CIImage, previousLayers: [Int: CIImage] = [:], renderer: SurfaceRenderer? = nil) throws -> CIImage {
        let box = input.extent
        guard (1...16_384).contains(box.width), (1...16_384).contains(box.height),
              box.width * box.height <= 16_777_216, box.minX.isFinite, box.minY.isFinite,
              time.isFinite, time >= 0, time < 1e12, pointer.x.isFinite, pointer.y.isFinite else {
            throw SceneDrawingError.budget("image filter dimensions")
        }
        let frame = WorkshopFrame(rect: box, values: tracks.mapValues { $0.at(time) },
                                  time: time.truncatingRemainder(dividingBy: 432_000),
                                  pointer: CGPoint(x: Double(pointer.x).clamped(to: 0...1), y: Double(pointer.y).clamped(to: 0...1)))
        if let ripple {
            return try ripple.apply(input, frame: frame, active: pointerActive, pressed: pointerDown, collision: mask)
        }
        if kind == .swing, let lens {
            return try lens.swing(input, frame: frame, flags: flags, mask: mask)
        }
        if let lens {
            return try lens.workshopLens(input, frame: frame, flags: flags, mask: mask)
        }
        if kind == .refraction, let renderer, let map, referenceID == nil,
           renderer.texture(for: input) != nil, renderer.stream.texture(for: canvas) != nil,
           box.origin == .zero, box == box.integral, !map.isAnimated, mask?.isAnimated != true,
           let water = try renderer.refract(input, over: canvas, frame: frame, map: map, mask: mask) {
            return water
        }
        if kind == .nitro, let renderer, let noise = map?.frame(at: time) ?? noise,
           referenceID == nil, box.origin == .zero, box == box.integral,
           map != nil || renderer.texture(for: input) != nil {
            return try renderer.nitro(input, noise: noise, mask: mask, frame: frame,
                                      writeAlpha: (flags["WRITEALPHA"] ?? 0) > 0,
                                      blend: map == nil ? nil : flags["BLENDMODE"] ?? 22,
                                      animated: map?.isAnimated == true)
        }
        let result: CIImage
        if let referenceID, previousLayers[referenceID] == nil {
            throw SceneDrawingError.invalid("unavailable effect layer")
        }
        switch kind {
        case .crtscreen: result = try display(input, frame)
        case .lensdistorsion: result = lensDistortion(input, frame)
        case .tonemapping: result = toneMap(input, frame)
        case .distortionglitch: result = try glitch(input, frame)
        case .cornersway: result = sway(input, frame)
        case .backgroundblend, .clippingmask: result = try composite(input, frame: frame, canvas: canvas)
        case .roundedmask, .framebuilder: result = try shape(input, frame)
        case .audioresponsiveoscilloscope, .audioline: result = try trace(input, frame, spectrum: spectrum)
        case .proceduralnoise:
            let reference = referenceID.flatMap { previousLayers[$0] }
            if usesProjectedNoise, let renderer, box.origin == .zero, box == box.integral, let noise {
                result = try renderer.projectedNoise(input, frame: frame, flags: flags, noise: noise, reference: reference)
            } else {
                result = try turbulence(input, frame, reference: reference)
            }
        case .scaledpixels:
            let scale = 1 / frame.scalar("resolutionscale", 1).clamped(to: 1.0 / 128...1)
            result = input.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputCenterKey: CIVector(x: box.midX, y: box.midY), kCIInputScaleKey: scale
            ])
        case .fadeout:
            let lifetime = frame.scalar("ageinseconds", 1).clamped(to: 0.001...432_000)
            result = input.tint(.white, alpha: max(0, 1 - time / lifetime))
        case .transform, .skew, .irismovement, .refraction, .periodicshake, .depthmap:
            result = try warp(input, frame: frame, canvas: canvas, map: map?.frame(at: time) ?? noise)
        case .layeredblur, .pyramidbloom, .lightbloom:
            result = bloom(input, frame: frame, sourceMask: map?.frame(at: time))
        default:
            result = try filter(input, frame: frame, map: map?.frame(at: time) ?? noise, spectrum: spectrum)
        }
        // Preserve the exact backing texture when the filter is idle.
        if result === input { return input }
        // A translated or scaled source can have a smaller extent. Keep the
        // entire original layer so the next effect sees stable coordinates.
        let cropped = result.cropped(to: box)
        let image = cropped.extent == box ? cropped
            : cropped.composited(over: CIImage(color: .clear).cropped(to: box))
        guard let mask else { return image }
        return frame.mix(image, over: input, mask: frame.fit(mask.frame(at: time)))
    }

    /// Deterministic, finite noise for scan lines, sharpening dither and flow.
    static func noiseImage() -> CIImage {
        var state: UInt32 = 0x8c031
        var pixels = Data(count: 128 * 128 * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            state = state &* 1664525 &+ 1013904223
            let channel = UInt8(state >> 24)
            pixels[i] = channel
            pixels[i + 1] = channel
            pixels[i + 2] = channel
            pixels[i + 3] = 255
        }
        return CIImage(bitmapData: pixels, bytesPerRow: 512, size: CGSize(width: 128, height: 128),
                       format: .RGBA8, colorSpace: nil)
    }

    private static func hueRamp() -> CIImage {
        let width = 192
        var pixels = Data(count: width * 4)
        for i in 0..<width {
            for channel in 0..<3 {
                let phase = Double((i + (3 - channel) * (width / 3)) % width) * 6 / Double(width)
                let level = (abs(phase - 3) - 1).clamped(to: 0...1)
                pixels[4 * i + channel] = UInt8((level * 255).rounded())
            }
            pixels[4 * i + 3] = 255
        }
        return CIImage(bitmapData: pixels, bytesPerRow: width * 4, size: CGSize(width: width, height: 1),
                       format: .RGBA8, colorSpace: nil)
    }
}

struct WorkshopFrame {
    let rect: CGRect
    let values: [String: Vector]
    let time: Double
    let pointer: CGPoint

    func scalar(_ name: String, _ fallback: Double = 0) -> Double { values[name]?.x ?? fallback }
    func factor(_ name: String, _ fallback: Double = 1) -> Double { scalar(name, fallback).clamped(to: 0...1) }
    func color(_ name: String, _ fallback: Vector = .white, alpha: Double = 1) -> CIColor {
        let rgb = values[name] ?? fallback
        return CIColor(red: rgb.x.clamped(to: 0...4), green: rgb.y.clamped(to: 0...4),
                       blue: rgb.z.clamped(to: 0...4), alpha: alpha.clamped(to: 0...1))
    }
    func fit(_ image: CIImage) -> CIImage {
        let target = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / image.extent.width, y: rect.height / image.extent.height)
            .translatedBy(x: -image.extent.minX, y: -image.extent.minY)
        return image.transformed(by: target).cropped(to: rect)
    }
    func mix(_ image: CIImage, over base: CIImage, mask: CIImage) -> CIImage {
        image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: base, kCIInputMaskImageKey: mask
        ]).cropped(to: rect)
    }
    func mix(_ image: CIImage, over base: CIImage, amount: Double) -> CIImage {
        if amount <= 0 { return base }
        if amount >= 1 { return image }
        let mask = CIImage(color: CIColor(red: amount, green: amount, blue: amount)).cropped(to: rect)
        return mix(image, over: base, mask: mask)
    }
    func tile(_ image: CIImage, scale: Double, shift: CGPoint = .zero) -> CIImage {
        let factor = scale.clamped(to: 0.01...1024)
        let transform = CGAffineTransform(translationX: shift.x, y: shift.y).scaledBy(x: factor, y: factor)
        return image.applyingFilter("CIAffineTile", parameters: [kCIInputTransformKey: transform]).cropped(to: rect)
    }
}
