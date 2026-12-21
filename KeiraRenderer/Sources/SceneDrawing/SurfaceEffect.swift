// SPDX-License-Identifier: MIT
import CoreImage
import Metal
import SceneInput

/// Fixed operators for exported image passes. Neither the shader nor the
/// dispatch dimensions come from a wallpaper program. The input is always
/// a bounded, finite frame and only validated local textures reach Metal.
struct SurfaceEffect {
    enum Kind: UInt32 {
        case shake = 1, waterwaves, foliagesway, waterripple, waterflow, pulse, scroll, shine
        case godrays, twirl, iris, vhs, filmgrain, perspective
        case xray, blend, clouds, fire, reflection, colorkey, depthparallax, watercaustics, spin, fringe, shafts, paint
        case sampledGrain, sampledTint
        // Modes 29 through 32 are renderer-internal passes.
        case fisheye = 33

        static let names: [String: Kind] = [
            "shake": .shake, "waterwaves": .waterwaves, "foliagesway": .foliagesway,
            "waterripple": .waterripple, "waterflow": .waterflow, "pulse": .pulse,
            "scroll": .scroll, "shine": .shine, "godrays": .godrays, "lightshafts": .shafts, "twirl": .twirl,
            "iris": .iris, "vhs": .vhs, "filmgrain": .filmgrain, "perspective": .perspective,
            "xray": .xray, "blend": .blend, "clouds": .clouds, "fire": .fire, "reflection": .reflection,
            "colorkey": .colorkey, "depthparallax": .depthparallax, "watercaustics": .watercaustics,
            "spin": .spin, "chromaticaberration": .fringe
        ]
    }

    let referenceID: Int?
    private let operation: Kind
    let renderer: SurfaceRenderer
    private let mask: Texture?
    private let map: Texture?
    private let directionMask: Texture?
    private let inputs: [Track]
    private let audio: Track?
    private var writeCloudAlpha: Track?
    private var causticStyle: (mode: Track, blend: Track)?
    private var projectionCorners: [Track]?
    private var rayNoiseSoftness: Track?
    private var shaftRadius: Track?
    private var shaftExponent: Track?
    private var shaftStyle: (mode: Int, corner: Int, softness: Track, frequency: Track)?
    private var shaftArc: (start: Track, end: Track)?
    private(set) var directLight = false
    private let frequencies: (Double, Double)
    var usesSpectrum: Bool { audio != nil }
    var isStatic: Bool {
        if operation == .sampledGrain { return inputs[4].isConstant && inputs[4].at(0).x <= 0 }
        if operation == .xray || operation == .depthparallax { return false }
        if operation == .shine && inputs[9].at(0).x != 0 { return false }
        if let causticStyle, !causticStyle.mode.isConstant || !causticStyle.blend.isConstant { return false }
        if rayNoiseSoftness?.isConstant == false { return false }
        if projectionCorners?.allSatisfy(\.isConstant) == false { return false }
        if shaftRadius?.isConstant == false || shaftExponent?.isConstant == false { return false }
        if shaftStyle?.softness.isConstant == false || shaftStyle?.frequency.isConstant == false { return false }
        if shaftArc?.start.isConstant == false || shaftArc?.end.isConstant == false { return false }
        if operation == .waterwaves, inputs[4].at(0).x != 0 && inputs[6].at(0).x != 0 { return false }
        if operation == .waterripple, map != nil, inputs[4].at(0).x != 0 { return false }
        return inputs.allSatisfy(\.isConstant) && writeCloudAlpha?.isConstant != false && mask?.isAnimated != true && map?.isAnimated != true &&
            directionMask?.isAnimated != true && !usesSpectrum &&
            ([.perspective, .reflection, .blend, .colorkey, .fringe, .fisheye, .paint].contains(operation) || (operation != .filmgrain && operation != .vhs && inputs[0].at(0).x == 0 &&
                (operation != .scroll || inputs[1].at(0).x == 0)))
    }

    /// Reuse the exact same color, coverage and opacity tracks in a chain.
    init(paintWith renderer: SurfaceRenderer, color: Track, amount: Track, mask: Texture?, mode: Int, opacity: Bool) {
        operation = .paint
        self.mask = mask
        map = nil
        directionMask = nil
        referenceID = nil
        self.renderer = renderer
        audio = nil
        frequencies = (0, 1)
        inputs = [Track(.zero), amount, color, Track(Vector(Double(mode), opacity ? 1 : 0, 0, 0))]
    }

    init(kind: Kind, passes: [Object], bindings: Bindings, resources: SceneResources) throws {
        operation = kind
        var parameters = Object(), combos = Object()
        var textures: [Int: Texture] = [:]
        var layerID: Int?
        var neutralWhite = false
        var rippleNormalFirst = false
        let ray = kind == .shine || kind == .godrays
        for (index, pass) in passes.enumerated() {
            try pass.rejectActive(["command", "target", "bind"])
            if let values = pass["constantshadervalues"] as? Object {
                for (key, value) in values {
                    let lower = key.lowercased()
                    let label = "ui_editor_properties_"
                    let alias = lower.hasPrefix(label)
                        ? String(lower.dropFirst(label.count)).replacingOccurrences(of: "_", with: "") : lower
                    if parameters[alias] == nil || alias == key { parameters[alias] = value }
                }
            }
            if let values = pass["combos"] as? Object { combos.merge(values) { _, new in new } }
            guard let raw = pass["textures"] else { continue }
            guard let slots = raw as? [Any], slots.count <= 8 else { throw SceneDrawingError.invalid("effect maps") }
            for (i, slot) in slots.enumerated() {
                if slot is NSNull || slot as? String == "" { continue }
                guard let path = slot as? String else { throw SceneDrawingError.invalid("map name") }
                let key = path.lowercased()
                // Both sampler orders exist. Only invert the default when
                // the first auxiliary sampler is the built-in normal map.
                if kind == .waterripple, i == 1 {
                    let name = key.replacingOccurrences(of: "\\", with: "/")
                    rippleNormalFirst = ["effects/waterripplenormal", "effects/waterripplenormal.tex",
                                         "effects/waterripplenormal.png"].contains(name)
                }
                if i == 1 && kind == .blend && ["util/white","util/white.tex"].contains(key) { neutralWhite = true }
                if i == 2 && kind == .shake && ["util/white","util/white.tex"].contains(key) { continue }
                if kind == .blend, index == 0, i == 7, !key.hasPrefix("_rt_") {
                    guard textures[2] == nil else { throw SceneDrawingError.invalid("duplicate blend mask") }
                    textures[2] = try resources.image(path)
                    continue
                }
                if ray && key.hasPrefix("_rt_") { continue }
                if i == 1, kind == .xray || kind == .blend, key.hasPrefix("_rt_imagelayercomposite_") {
                    let parts = key.dropFirst("_rt_imagelayercomposite_".count).split(separator: "_")
                    guard parts.count == 2, ["a","b"].contains(parts[1]),
                          let id = Int(parts[0]), id >= 0 else { throw SceneDrawingError.invalid("effect layer ID") }
                    layerID = id
                    continue
                }
                guard index == 0 || ray, (1...(kind == .watercaustics ? 5 : 3)).contains(i), !path.lowercased().hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("effect sampler")
                }
                textures[i] = try resources.image(path)
            }
        }
        // Older exports used localized UI keys, sometimes with the name of
        // the effect repeated. An explicit canonical control always wins.
        if kind == .pulse {
            for key in ["speed", "phase", "amount", "bounds"] where parameters[key] == nil {
                parameters[key] = parameters["pulse" + key]
            }
        }
        for key in ["min", "max"] where parameters["frequency" + key] == nil {
            parameters["frequency" + key] = parameters["ui_editor_particle_element_frequency_" + key]
        }
        referenceID = layerID
        let usesStockPhase = kind == .foliagesway && (parameters["speeduv"] != nil || parameters["speed"] == nil)
        if textures[2] == nil, usesStockPhase || ray || kind == .shafts {
            // The scene can omit the built-in noise field. A supplied map
            // still takes precedence and missing shared assets stay optional.
            do { textures[2] = try resources.image(kind == .godrays ? "util/clouds_256" : "util/noise") }
            catch SceneInputError.missing { }
        }
        if kind == .filmgrain && textures[1] == nil {
            do { textures[1] = try resources.image("util/noise") }
            catch SceneInputError.missing { }
        }
        if kind == .watercaustics {
            let fields = try resources.causticMaps(textures)
            textures[2] = fields?.0
            textures[3] = fields?.1
        }
        let reversed = rippleNormalFirst || [.filmgrain, .pulse, .xray, .blend, .clouds, .depthparallax, .vhs, .sampledGrain, .sampledTint].contains(kind)
        mask = textures[reversed ? 2 : 1]
        map = textures[reversed ? 1 : 2]
        directionMask = textures[3]
        func track(_ name: String, _ x: Double, _ y: Double? = nil, _ z: Double? = nil) throws -> Track {
            try bindings.track(parameters, name, Vector(x, y ?? x, z ?? x, 1), count: z != nil ? 3 : y != nil ? 2 : 1)
        }
        func flag(_ name: String, _ defaultValue: Double) throws -> Track {
            try bindings.track(combos, name, Vector(repeating: defaultValue))
        }
        if try bindings.scalar(combos, "AUDIOPROCESSING") > 0 {
            audio = try track("audioamount", 1)
        } else { audio = nil }
        frequencies = try (bindings.scalar(parameters, "frequencymin", 0).clamped(to: 0...1),
                           bindings.scalar(parameters, "frequencymax", 1).clamped(to: 0...1))
        if [.waterwaves, .waterripple, .reflection, .watercaustics].contains(kind),
           try bindings.scalar(combos, "PERSPECTIVE") == 1 {
            projectionCorners = try [track("point0", 0, 0), track("point1", 1, 0),
                                     track("point2", 1, 1), track("point3", 0, 1)]
        }
        switch kind {
        case .paint: throw SceneDrawingError.invalid("inline paint")
        case .shake:
            inputs = try [track("speed", 1), track("strength", 0.1), track("friction", 1, 1),
                          track("bounds", 0, 1), flag("DIRECTION", 0), flag("NOISE", 0)]
        case .waterwaves:
            inputs = try [track("speed", 5), track("strength", 0.1), track("scale", 200),
                          track("direction", 0), flag("DUALWAVES", 0), track("exponent", 1),
                          track("speed2", 3), track("scale2", 66), track("direction2", 0),
                          track("offset2", 0), track("exponent2", 1)]
        case .foliagesway:
            inputs = try [track(parameters["speeduv"] == nil ? "speed" : "speeduv", 5), track("strength", 0.4), track("scale", 0.05),
                          track("scrolldirection", 0), track("phase", 0.5), track("ratio", 0.3), track("power", 1),
                          Track(Vector(repeating: parameters["speeduv"] == nil && parameters["speed"] != nil ? 1 : 0))]
        case .waterripple:
            let scale = parameters["scale"] == nil ? "ripplescale" : "scale"
            inputs = try [track("animationspeed", 0.15), track("ripplestrength", 0.1), track(scale, 1),
                          track("scrolldirection", 0), track("scrollspeed", 0), track("ratio", 1),
                          flag("SPECULAR", 0), track("ripplespecularpower", 1),
                          track("ripplespecularstrength", 1), track("ripplespecularcolor", 1, 1, 1)]
        case .waterflow:
            inputs = try [track("speed", 1), track("strength", 1), track("phasescale", 2), track("feather", 0.4)]
        case .pulse:
            let hasTint = parameters["tinthigh"] != nil || parameters["tintlow"] != nil
            inputs = try [track("speed", 3), track("amount", 1), track("bounds", 0, 1),
                          track("phase", 0), track("power", 1), track("tintlow", 1, 1, 1),
                          track("tinthigh", 1, 1, 1), flag("PULSEALPHA", hasTint ? 0 : 1), flag("PULSECOLOR", hasTint ? 1 : 0),
                          track("noiseamount", 0), track("noisespeed", 0.5)]
        case .scroll:
            inputs = try [track("speedx", 0), track("speedy", 0), track("repeat", 1, 1)]
        case .spin:
            inputs = try [track("speed", 1), track("phase", 0), track("size", 2), track("angle", 0),
                          track("center", 0.5, 0.5), track("ratio", 1), track("feather", 0.005)]
        case .fisheye:
            inputs = try [track("center", 0.5, 0.5), track("distortion", 0), track("size", 1)]
        case .fringe:
            inputs = try [track("centerfalloff", 1), track("strength", 0.1), track("center", 0.5, 0.5)]
        case .shafts:
            guard let mode = Int(exactly: try bindings.scalar(combos, "RAYMODE")), (0...2).contains(mode),
                  let corner = Int(exactly: try bindings.scalar(combos, "RAYCORNER")), (0...3).contains(corner)
            else { throw SceneDrawingError.invalid("light shaft direction") }
            directLight = try bindings.scalar(combos, "DIRECTDRAW") != 0
            shaftStyle = try (mode, corner, track("raysmoothness", 0.5), track("noisescale", 1))
            if mode == 1 {
                shaftArc = try (track("rayzstartangle", 0), track("rayzzendangle", 1))
            }
            shaftRadius = try track("rayradius", 0)
            shaftExponent = try track("colorwexponent", 1)
            inputs = try [track("rayspeed", 0.3), track("colorwintensity", 1), track("point0", 0, 0),
                          track("point1", 1, 0), track("point2", 1, 1), track("point3", 0, 1),
                          track("colorastart", 1, 1, 1), track("colorend", 1, 1, 1),
                          track("rayfeather", 0.2, 0.1), track("rayscale", 1, 1), track("noiseamount", 0.3)]
        case .shine:
            inputs = try [track("noisespeed", 0.15), track("rayintensity", 1), track("raylength", 0.1),
                          track("direction", 0), track("blurscale", 1, 1), track("color", 1, 1, 1),
                          track("raythreshold", 0.5), track("noiseamount", 0.4), track("noisescale", 3),
                          track("speed", 0)]
        case .godrays:
            inputs = try [track(parameters["speed"] == nil ? "noisespeed" : "speed", 0.15),
                          track("rayintensity", 1), track("raylength", 0.15), track("direction", 0),
                          track("center", 0.5, 0.5), track("color", 1, 1, 1), track("raythreshold", 0),
                          track("noiseamount", 0.4), track("noisescale", 3), track("blurscale", 1, 1),
                          flag("CASTER", 0)]
            rayNoiseSoftness = try track("noisesmoothness", 0.2)
        case .twirl:
            inputs = try [track("speed", 1), track("amount", 0.4), track("size", 0.5),
                          track("center", 0.5, 0.5), track("angle", 0), track("phase", 0), track("feather", 0.5)]
        case .iris:
            inputs = try [track("speed", 1), track("noiseamount", 0.5), track("scale", 1, 1),
                          track("phase", 0), track("rough", 0.2)]
        case .vhs:
            inputs = try [track("speed", 1), track("strength", 1), track("scale", 0.3),
                          track("distortionstrength", 1), track("chromatic", 0.3),
                          track("distortionwidth", 1), track("distortionspeed", 1)]
        case .sampledTint:
            guard map != nil, let mode = combos["HUEMODE"], combos.count == 1,
                  [0.0, 1.0].contains(try number(mode, field: "tint variant", default: -1)),
                  Set(parameters.keys).isSubset(of: ["speedx", "brightness", "length", "colormode"]) else {
                throw SceneDrawingError.invalid("sampled tint")
            }
            inputs = try [track("speedx", 0.2), track("brightness", 1), track("length", 1),
                          track("colormode", 1), flag("HUEMODE", 0)]
        case .sampledGrain:
            guard map != nil else { throw SceneDrawingError.invalid("grain signal") }
            inputs = try [track("speed", 1), track("strength", 2), track("scale", 10), track("power", 0.5),
                          track("noisefx", 1), flag("BLENDMODE", 12), flag("GREYSCALE", 1)]
        case .filmgrain:
            inputs = try [track("speed", 1), track("strength", 0.05), track("scale", 1),
                          track("exponent", 0.5), flag("GREYSCALE", 1)]
        case .xray, .blend:
            guard map != nil || referenceID != nil else { throw SceneDrawingError.invalid("overlay input") }
            inputs = try [track("size", 0.2), track("multiply", 1), track("alpha", 1),
                          track("blendangle", 0), track("blendoffset", 0, 0), track("blendscale", 1, 1),
                          track("ui_editor_particle_element_exponent", 2), flag("BLENDMODE", neutralWhite ? -1 : 0),
                          flag("WRITEALPHA", kind == .xray ? 1 : 0)]
        case .watercaustics:
            causticStyle = try (flag("MODE", 0), flag("BLENDMODE", 32))
            inputs = try [track("speed", 0.2), track("brightness", 1), track("granularity", 1),
                          track("colorstart", 0.7, 0.9, 1), track("glow", 0.5), track("colorend", 0.4, 0.6, 1),
                          track("distortion", 2), track("chromaticaberration", 1), track("timeoffset", 0),
                          track("alpha", 1), track("blur", 0)]
        case .clouds, .fire:
            if kind == .clouds { writeCloudAlpha = try flag("WRITEALPHA", 0) }
            let start = kind == .clouds ? 1.0 : 0.25
            inputs = try [track("speed", 0.2, 0.1), track("alpha", 1), track("scale", 1, 1),
                          track("colorstart", start, start, start),
                          track("colorend", 1, 1, 1), track("threshold", kind == .clouds ? 0 : 0.5),
                          track("smoothness", 0.2), track("distortion", 0.1),
                          track("feather", kind == .clouds ? 0.5 : 0.2), flag("BLENDMODE", 0),
                          flag("SHADING", 1)]
        case .reflection:
            inputs = try [track("direction", 0), track("alpha", 1), track("offset", 0), flag("BLENDMODE", 9)]
        case .colorkey:
            inputs = try [track("tolerance", 0.1), track("alpha", 1), track("color", 0, 1, 0), track("fuzziness", 0.05)]
        case .depthparallax:
            inputs = try [track("sens", 1), track("scale", 1, 1), track("center", 0.5), flag("QUALITY", 1)]
        case .perspective:
            inputs = try [track("point0", 0, 0), track("point1", 1, 0), track("point2", 1, 1), track("point3", 0, 1)]
        }
        renderer = try resources.surfaceRenderer()
    }

    func samplesSource(at scale: CGFloat) -> Bool {
        switch operation {
        // Water normals can jump across many original texels between
        // adjacent pixels. At half size and below, filter a full level
        // before the warp. The reduced source is cached across frames.
        case .waterripple: scale > 0.5
        case .shake, .waterwaves, .foliagesway, .depthparallax, .twirl, .iris, .scroll: true
        default: false
        }
    }

    var canFuse: Bool {
        // A displaced coverage matte blends two colors, not two coordinates.
        if operation == .shake && directionMask != nil { return false }
        if operation == .waterripple, !inputs[6].isConstant || inputs[6].at(0).x != 0 { return false }
        return switch operation {
        case .shake, .waterwaves, .foliagesway, .waterripple, .pulse, .paint,
             .twirl, .iris, .colorkey, .depthparallax, .filmgrain: true
        case .scroll: mask == nil
        default: false
        }
    }

    // Multi-sample operations must still start their own chain. A later
    // warp can move the lookup coordinates of all their input samples.
    var startsChain: Bool {
        canFuse || operation == .vhs || operation == .waterflow || operation == .perspective || operation == .shake
    }

    var isScroll: Bool { operation == .scroll }

    /// Give each repetition its own texels before point-sampling the
    /// finished layer. A tiny tile is otherwise thinned to a few columns.
    // A composition that scrolls one complete copy can translate and clip
    // its children directly without rasterizing the off-screen scene first.
    var translatesComposition: Bool {
        guard operation == .scroll, mask == nil, inputs[2].isConstant else { return false }
        let copies = inputs[2].at(0)
        return copies.x == 1 && copies.y == 1
    }

    func scrollPhase(at time: Double) -> CGPoint {
        let x = inputs[0].at(time).x, y = inputs[1].at(time).x
        let copies = inputs[2].at(time)
        // Speed is signed quadratic in layer widths. V starts at the top.
        let dx = x * abs(x) * time * copies.x
        let dy = 1 - (1 + y * abs(y) * time) * copies.y
        return CGPoint(x: dx.truncatingRemainder(dividingBy: 1), y: dy.truncatingRemainder(dividingBy: 1))
    }

    func scrollExtent(_ bounds: CGRect, time: Double) -> CGRect? {
        guard operation == .scroll, mask == nil else { return nil }
        let copies = inputs[2].at(time)
        let w = ceil(bounds.width * max(1, abs(copies.x)))
        let h = ceil(bounds.height * max(1, abs(copies.y)))
        guard w <= 16_384, h <= 16_384, w * h <= 16_777_216 else { return nil }
        return CGRect(x: 0, y: 0, width: w, height: h)
    }

    func apply(to input: CIImage, time: Double, spectrum: [Float], pointer: CGPoint, parallaxPointer: CGPoint? = nil,
               previousLayers: [Int: CIImage], following: [SurfaceEffect] = [], target: CGRect? = nil,
               pointScroll: Bool = false, artwork: CIImage? = nil, filtered: Bool = false,
               sourceTint: Vector = .white, normalized: Bool = false) throws -> CIImage {
        guard following.count < 8, following.isEmpty || (startsChain && following.allSatisfy(\.canFuse)) else {
            throw SceneDrawingError.invalid("surface chain")
        }
        if operation == .sampledGrain, inputs[4].at(time).x <= 0 { return input }
        var images: [CIImage?] = [input]
        var values: [SIMD4<Float>] = []
        var immutableMaps: UInt32 = 0, normalizedMaps: UInt32 = 0
        for stage in [self] + following {
            let index = images.count - 1
            if stage.mask?.isAnimated == false { immutableMaps |= 1 << index }
            if stage.referenceID == nil, stage.map?.isAnimated == false { immutableMaps |= 2 << index }
            if stage.directionMask?.isAnimated == false { immutableMaps |= 4 << index }
            if stage.mask?.normalizedArtwork == true { normalizedMaps |= 1 << index }
            if stage.map?.normalizedArtwork == true { normalizedMaps |= 2 << index }
            if stage.directionMask?.normalizedArtwork == true { normalizedMaps |= 4 << index }
            let position = stage.operation == .depthparallax ? (parallaxPointer ?? pointer) : pointer
            try stage.encode(time: time, spectrum: spectrum, pointer: position, previousLayers: previousLayers,
                             images: &images, values: &values)
        }
        if pointScroll && operation == .scroll { values[3].z = 1 }
        return try renderer.apply(images, uniforms: values, target: target, immutableMaps: immutableMaps,
                                  normalizedMaps: normalizedMaps, artwork: artwork, filtered: filtered, sourceTint: sourceTint, normalized: normalized)
    }

    private func encode(time: Double, spectrum: [Float], pointer: CGPoint, previousLayers: [Int: CIImage],
                        images: inout [CIImage?], values: inout [SIMD4<Float>]) throws {
        let secondary: CIImage?
        if let referenceID {
            guard let image = previousLayers[referenceID] else { throw SceneDrawingError.invalid("unavailable effect layer") }
            secondary = image
        } else { secondary = map?.frame(at: time) }
        var modulation: Float = 1
        if let audio, spectrum.count == 128 {
            let start = Int(frequencies.0 * 63), end = max(start, Int(frequencies.1 * 63))
            var sum: Float = 0
            for index in start...end { sum += min(1, max(0, (spectrum[index] + spectrum[index + 64]) / 2)) }
            modulation = 1 + sum / Float(end - start + 1) * Float(audio.at(time).x.clamped(to: -16...16))
        }
        var uniforms = [SIMD4<Float>](repeating: .zero, count: 12)
        uniforms[0] = SIMD4(Float(operation.rawValue), Float(time.truncatingRemainder(dividingBy: 432000)),
                            modulation, Float((mask == nil ? 0 : 1) + (secondary == nil ? 0 : 2) + (directionMask == nil ? 0 : 4)))
        if (operation == .shake || operation == .waterflow), mask?.texFormat == 8 { uniforms[0].w += 8 }
        for (i, track) in inputs.enumerated() {
            uniforms[i + 1] = SIMD4<Float>(track.at(time))
        }
        if operation == .waterflow { SurfaceWater.flow(into: &uniforms) }
        if operation == .waterripple { SurfaceWater.ripple(into: &uniforms) }
        if [.waterwaves, .waterripple, .reflection, .watercaustics].contains(operation) {
            SurfaceMotion.project(projectionCorners?.map { $0.at(time) }, into: &uniforms)
        }
        if let causticStyle {
            uniforms[11].y = Float(causticStyle.mode.at(time).x)
            uniforms[11].z = Float(causticStyle.blend.at(time).x)
            uniforms[11].w = map == nil ? 0 : 1
        }
        if operation == .foliagesway {
            SurfaceMotion.sway(into: &uniforms)
        }
        if operation == .perspective {
            SurfaceMotion.project(inputs.map { $0.at(time) }, into: &uniforms)
        }
        if let rayNoiseSoftness {
            uniforms[11].y = Float(rayNoiseSoftness.at(time).x.clamped(to: 0.0001...1))
        }
        if let shaftRadius, let shaftExponent, let shaftStyle {
            uniforms[11].y = Float(shaftRadius.at(time).x.clamped(to: 0...1))
            uniforms[11].z = Float(shaftExponent.at(time).x.clamped(to: 0.01...16))
            uniforms[1].w = Float(shaftStyle.mode)
            uniforms[11].w = directLight ? 1 : 0
            uniforms[2].y = Float(shaftStyle.corner)
            uniforms[2].z = Float(shaftStyle.softness.at(time).x.clamped(to: 0...1))
            uniforms[2].w = Float(shaftStyle.frequency.at(time).x.clamped(to: 0...64))
            if let shaftArc {
                uniforms[1].y = Float(shaftArc.start.at(time).x.clamped(to: 0...1))
                uniforms[1].z = Float(shaftArc.end.at(time).x.clamped(to: 0...1))
            }
        }
        if operation == .scroll {
            let phase = scrollPhase(at: time)
            uniforms[1].x = Float(phase.x)
            uniforms[2].x = Float(phase.y)
            uniforms[3].z = 0
        }
        if operation == .iris {
            // One gaze offset per layer keeps pupils and catchlights aligned
            // when they share the same phase, even on a seek.
            let t = time.truncatingRemainder(dividingBy: 432000) * inputs[0].at(time).x + inputs[3].at(time).x
            let tick = floor(t)
            let duration = inputs[4].at(time).x.clamped(to: 0.01...1)
            let ramp = ((1 - cos(.pi * (t - tick))) * 0.5 - 1 + duration) / duration
            let progress = ramp.clamped(to: 0...1)
            func gaze(_ beat: Double) -> SIMD2<Double> {
                let amplitude = sin(beat * 1.9)
                return SIMD2(sin(beat * 2.5), sin(beat * 5)) * amplitude
            }
            let from = gaze(tick)
            let jitter = SIMD2(sin(t), cos(t)) * inputs[1].at(time).x
            let offset = from + (gaze(tick + 1) - from) * (progress * progress * (3 - 2 * progress)) + jitter
            let scale = inputs[2].at(time)
            uniforms[6] = SIMD4(Float(offset.x * scale.x * 0.001), Float(-offset.y * scale.y * 0.001), 0, 0)
        }
        if operation == .clouds {
            uniforms[11].y = Float(writeCloudAlpha?.at(time).x ?? 0)
        }
        if operation == .xray || operation == .depthparallax {
            uniforms[11] = SIMD4(Float(pointer.x),Float(pointer.y),0,0)
        }
        images.append(contentsOf: [mask?.frame(at: time), secondary, directionMask?.frame(at: time)])
        values.append(contentsOf: uniforms)
    }
}

final class SurfaceRenderer {
    private let device: MTLDevice
    let stream: SceneCommands
    private var uploadGeneration = 0
    let context: CIContext
    let canvas: SceneCanvas?
    private let pipeline: MTLComputePipelineState
    private let chain: MTLComputePipelineState
    private let motion: MTLComputePipelineState
    private let singleMotion: MTLComputePipelineState
    private let shine: MTLComputePipelineState
    private let gaussian: MTLComputePipelineState
    private let quarter: MTLComputePipelineState
    let space = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    private struct SourceKey: Hashable {
        let owner: ObjectIdentifier
        let width, height: Int
        let direct, filtered: Bool
        let tint: Vector
    }
    private var sourcesByImage: [SourceKey: (CIImage, MTLTexture)] = [:]
    private(set) var cachedSourceBytes = 0

    private struct MapKey: Hashable {
        let image: ObjectIdentifier
        let limit: Int
        let scalar: Bool
    }
    // Retain the owner to prevent an identifier from being reused for an
    // unrelated image. No canvas, video, atlas or layer outputs enter here.
    private var uploads: [MapKey: (CIImage, MTLTexture)] = [:]
    private(set) var cachedMapBytes = 0
    private var lastOutput: (image: CIImage, texture: MTLTexture)?

    func reuse(_ image: CIImage, _ texture: MTLTexture) {
        if stream.active { lastOutput = (image, texture) }
    }

    private func checkUploads() {
        if uploadGeneration != stream.generation {
            sourcesByImage.removeAll()
            cachedSourceBytes = 0
            uploads.removeAll()
            cachedMapBytes = 0
            uploadGeneration = stream.generation
        }
    }

    /// Only for decoded normalized artwork without a tint or crop.
    func originalTexture(for image: CIImage) throws -> MTLTexture? {
        checkUploads()
        let size = image.extent
        guard size.origin == .zero, size == size.integral,
              (1...16_384).contains(size.width), (1...16_384).contains(size.height) else { return nil }
        let key = SourceKey(owner: ObjectIdentifier(image), width: Int(size.width), height: Int(size.height),
                            direct: false, filtered: false, tint: .white)
        if let cached = sourcesByImage[key] { return cached.1 }
        let remaining = 64 * 1024 * 1024 - cachedSourceBytes
        guard sourcesByImage.count < 128, key.width * key.height * 4 <= remaining else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: key.width, height: key.height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor), texture.allocatedSize <= remaining,
              let commands = stream.commandBuffer() else { return nil }
        context.render(image, to: texture, commandBuffer: commands, bounds: size, colorSpace: space)
        try stream.submit(commands, pixels: key.width * key.height)
        sourcesByImage[key] = (image, texture)
        cachedSourceBytes += texture.allocatedSize
        return texture
    }

    func texture(for image: CIImage) -> MTLTexture? {
        guard lastOutput?.image === image else { return nil }
        return lastOutput?.texture
    }

    func renderFrame(consumingQueue: MTLCommandQueue? = nil, _ body: () throws -> CIImage) throws -> CIImage {
        defer { lastOutput = nil }
        return try stream.frame(consumingQueue: consumingQueue, body)
    }

    init(queue: MTLCommandQueue? = nil) throws {
        let stream = try SceneCommands(queue: queue)
        self.stream = stream
        let commands = stream.queue, card = commands.device
        device = card
        context = CIContext(mtlCommandQueue: commands, options: [.workingColorSpace: space, .cacheIntermediates: false])
        let supportsFetch = card.supportsFamily(.apple1)
        let library = try card.makeLibrary(source: Self.source + (supportsFetch ? SceneCanvas.source : ""), options: nil)
        canvas = supportsFetch ? try SceneCanvas(device: card, library: library) : nil
        guard let function = library.makeFunction(name: "surface") else { throw SceneDrawingError.invalid("surface program") }
        pipeline = try card.makeComputePipelineState(function: function)
        guard let fused = library.makeFunction(name: "surfaceChain") else {
            throw SceneDrawingError.invalid("surface chain program")
        }
        chain = try card.makeComputePipelineState(function: fused)
        guard let warp = library.makeFunction(name: "surfaceMotion") else {
            throw SceneDrawingError.invalid("surface motion program")
        }
        motion = try card.makeComputePipelineState(function: warp)
        guard let one = library.makeFunction(name: "singleMotion") else { throw SceneDrawingError.invalid("single motion") }
        singleMotion = try card.makeComputePipelineState(function: one)
        guard let rays = library.makeFunction(name: "shinePass") else { throw SceneDrawingError.invalid("shine program") }
        shine = try card.makeComputePipelineState(function: rays)
        guard let blur = library.makeFunction(name: "surfaceBlur") else { throw SceneDrawingError.invalid("surface blur") }
        gaussian = try card.makeComputePipelineState(function: blur)
        guard let coarse = library.makeFunction(name: "quarterBlur") else { throw SceneDrawingError.invalid("coarse blur") }
        quarter = try card.makeComputePipelineState(function: coarse)
    }

    /// Close a lazy graph of at most 32 effects. Half floats preserve
    /// highlights and premultiplied transparency for the following page.
    func flatten(_ image: CIImage, bounds: CGRect, asCanvas: Bool = false) throws -> CIImage {
        let rect = bounds.integral
        guard rect.origin == .zero, (1...16_384).contains(rect.width), (1...16_384).contains(rect.height),
              rect.width * rect.height <= 33_554_432 else { throw SceneDrawingError.budget("effect checkpoint") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: Int(rect.width), height: Int(rect.height), mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = stream.temporary(descriptor), let commands = stream.commandBuffer(),
              let result = CIImage(mtlTexture: texture, options: [.colorSpace: space]) else {
            throw SceneDrawingError.invalid("effect checkpoint")
        }
        context.render(image, to: texture, commandBuffer: commands, bounds: rect, colorSpace: space)
        try stream.submit(commands, pixels: texture.width * texture.height)
        lastOutput = (result, texture)
        if asCanvas && bounds == rect { stream.registerCanvas(result, texture: texture) }
        return bounds == rect ? result : result.cropped(to: bounds)
    }

    /// At most two 512² RGBA8 images per temporal effect. Rasterize now so
    /// the next sample can release all textures belonging to the last tick.
    func historyImage(_ input: CIImage) throws -> CIImage {
        let rect = input.extent
        let scale = min(1, 512 / max(rect.width, rect.height))
        let image = input.transformed(by: .init(translationX: -rect.minX, y: -rect.minY))
            .transformed(by: .init(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(image, from: image.extent.integral, format: .RGBA8,
                                             colorSpace: space, deferred: false) else {
            throw SceneDrawingError.invalid("motion trail history")
        }
        return CIImage(cgImage: cg)
    }

    /// Composite two already positioned layers using the same transfer
    /// functions as the texture blend effect. No UV remapping or extra mask.
    func composite(_ layer: CIImage, over background: CIImage, mode: Int) throws -> CIImage {
        guard (1...32).contains(mode), background.extent == layer.extent,
              background.extent.origin == .zero, !background.extent.isInfinite,
              !background.extent.isEmpty else { throw SceneDrawingError.invalid("layer blend") }
        var values = [SIMD4<Float>](repeating: .zero, count: 12)
        values[0] = SIMD4(Float(SurfaceEffect.Kind.blend.rawValue), 0, 1, 2)
        values[2].x = 1
        values[3].x = 1
        values[6] = SIMD4(repeating: 1)
        values[8].x = Float(mode)
        // A screen-space layer composite accumulates coverage. A texture
        // blend inside a layer keeps its matte unless WRITEALPHA is set.
        values[9].x = 1
        return try apply([background, nil, layer, nil], uniforms: values).cropped(to: background.extent)
    }

    func apply(_ images: [CIImage?], uniforms: [SIMD4<Float>], target: CGRect? = nil,
               immutableMaps: UInt32 = 0, normalizedMaps: UInt32 = 0, artwork: CIImage? = nil, filtered: Bool = false,
               sourceTint: Vector = .white, normalized: Bool = false) throws -> CIImage {
        checkUploads()
        guard let image = images.first ?? nil, let commands = stream.commandBuffer() else {
            throw SceneDrawingError.invalid("surface input")
        }
        var length = UInt32(uniforms.count / 12)
        guard (1...8).contains(length), uniforms.count == Int(length) * 12,
              images.count == 1 + 3 * Int(length) else { throw SceneDrawingError.invalid("surface inputs") }
        var pixels = 0, allocated = 0, reused = 0
        func buffer(_ rect: CGRect, format: MTLPixelFormat = .rgba16Float, transient: Bool = false) throws -> MTLTexture {
            guard (1...16_384).contains(rect.width), (1...16_384).contains(rect.height),
                  rect.width * rect.height <= 16_777_216 else { throw SceneDrawingError.budget("surface dimensions") }
            pixels += Int(rect.width * rect.height)
            allocated += Int(rect.width * rect.height)
            guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(rect.width),
                                                                     height: Int(rect.height), mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            guard let result = transient ? stream.temporary(descriptor, reusing: &reused) : device.makeTexture(descriptor: descriptor) else {
                throw SceneDrawingError.budget("surface")
            }
            return result
        }
        let destination = target ?? image.extent.integral
        let paintFirst = length > 1 && uniforms[0].x == Float(SurfaceEffect.Kind.paint.rawValue)
        let motionOnly = stride(from: paintFirst ? 12 : 0, to: uniforms.count, by: 12).allSatisfy { offset in
            let op = uniforms[offset].x
            switch op {
            case Float(SurfaceEffect.Kind.waterripple.rawValue): return uniforms[offset + 7].x == 0
            case Float(SurfaceEffect.Kind.shake.rawValue): return images[offset / 4 + 3] == nil
            case Float(SurfaceEffect.Kind.waterwaves.rawValue), Float(SurfaceEffect.Kind.foliagesway.rawValue),
                 Float(SurfaceEffect.Kind.iris.rawValue),
                 Float(SurfaceEffect.Kind.twirl.rawValue), Float(SurfaceEffect.Kind.depthparallax.rawValue): return true
            default: return false
            }
        }
        // A pure UV warp cannot extend the range of its input. Restrict
        // byte storage to verified normalized art and non-amplifying tints.
        let bounded = normalized && artwork != nil && max(sourceTint.x, sourceTint.y, sourceTint.z) <= 1
        let output = try buffer(destination, format: motionOnly && !paintFirst && bounded ? .rgba8Unorm : .rgba16Float,
                                transient: true)
        var staged: [MapKey: (CIImage, MTLTexture)] = [:]
        var stagedBytes = 0
        let maps: [MTLTexture?] = try images.dropFirst().enumerated().map { slot, original in
            guard let original else { return nil }
            var item = original
            // UV samplers do not need a full 8K allocation for a small
            // viewport. Keep up to twice the target's linear resolution.
            let limit = min(4096, 2 * max(destination.width, destination.height))
            let factor = limit / max(item.extent.width, item.extent.height)
            if factor < 1 { item = item.transformed(by: .init(scaleX: factor, y: factor)) }
            let size = item.extent.integral
            let cacheable = immutableMaps & (1 << slot) != 0
            // Ordinary masks only supply red-channel coverage. Shake and
            // water flow carry an extra vector component (sometimes alpha).
            let operation = uniforms[(slot / 3) * 12].x
            let scalar = slot % 3 == 0 && operation != Self.nitroMode && operation != Float(SurfaceEffect.Kind.shake.rawValue)
                && operation != Float(SurfaceEffect.Kind.waterflow.rawValue)
            let key = MapKey(image: ObjectIdentifier(original), limit: factor < 1 ? Int(limit) : 0, scalar: scalar)
            if cacheable, let cached = uploads[key] ?? staged[key] {
                pixels += cached.1.width * cached.1.height
                guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
                return cached.1
            }
            // Decoded 8-bit maps need no half-float expansion. Retain
            // precision for filtered, wide-gamut and generated inputs.
            let knownByteMap = normalizedMaps & (1 << slot) != 0
            let raw = factor >= 1 && cacheable && (knownByteMap ||
                (original.cgImage?.bitsPerComponent == 8 && original.cgImage?.colorSpace?.name == CGColorSpace.sRGB))
            let format: MTLPixelFormat = scalar ? (raw ? .r8Unorm : .r16Float) : (raw ? .rgba8Unorm : .rgba16Float)
            let source = try buffer(size, format: format, transient: !cacheable)
            context.render(item, to: source, commandBuffer: commands, bounds: size, colorSpace: space)
            if cacheable, uploads.count + staged.count < 128,
               cachedMapBytes + stagedBytes + source.allocatedSize <= 64 * 1024 * 1024 {
                staged[key] = (original, source)
                stagedBytes += source.allocatedSize
            }
            return source
        }
        let source: MTLTexture
        let direct = target != nil && image.extent.width * image.extent.height <= CGFloat(50_331_648 - pixels)
        let key = artwork.flatMap { owner -> SourceKey? in
            guard target == nil || direct, image.extent.origin == .zero, image.extent == image.extent.integral,
                  (1...16_384).contains(image.extent.width), (1...16_384).contains(image.extent.height) else { return nil }
            return SourceKey(owner: ObjectIdentifier(owner), width: Int(image.extent.width),
                             height: Int(image.extent.height), direct: direct, filtered: filtered, tint: sourceTint)
        }
        if target == nil, let current = stream.texture(for: image) {
            source = current
            pixels += current.width * current.height
            guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
        } else if target == nil, let previous = lastOutput, previous.image === image {
            // Adjacent kernels on our own queue can sample the exact half-float
            // output. A crop, tint or other CI operation breaks object identity.
            source = previous.texture
            pixels += source.width * source.height
            guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
        } else if let key, let cached = sourcesByImage[key] {
            source = cached.1
            pixels += source.width * source.height
            guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
        } else {
            // Never reject a previously fitting chain for optional detail.
            // If the auxiliary maps consume the budget, resize before upload.
            let resize = CGAffineTransform(scaleX: destination.width / image.extent.width,
                                           y: destination.height / image.extent.height)
            let input = target != nil && !direct ? image.transformed(by: resize).cropped(to: destination) : image
            let raw = artwork === input && input.cgImage?.bitsPerComponent == 8 &&
                input.cgImage?.colorSpace?.name == CGColorSpace.sRGB
            // A decoded sRGB byte image remains in range after a
            // non-amplifying tint or reduction. Cropped TEX images often
            // no longer expose the original CGImage here.
            source = try buffer(input.extent.integral, format: raw || bounded ? .rgba8Unorm : .rgba16Float,
                                transient: key == nil)
            context.render(input, to: source, commandBuffer: commands, bounds: input.extent.integral, colorSpace: space)
        }
        var sources = [source] + maps.map { $0 ?? source }
        let godRays = uniforms[0].x == Float(SurfaceEffect.Kind.godrays.rawValue)
        if length == 1, godRays || uniforms[0].x == Float(SurfaceEffect.Kind.shine.rawValue) {
            // Two half-size targets alternate between the highlight extraction,
            // ray integration and separable blur. God rays need RGB and
            // coverage while shine uses a single intensity channel.
            let half = CGRect(x: 0, y: 0, width: (output.width + 1) / 2, height: (output.height + 1) / 2)
            let format: MTLPixelFormat = godRays ? .rgba8Unorm : .r16Float
            let a = try buffer(half, format: format, transient: true)
            let b = try buffer(half, format: format, transient: true)
            for (index, pair) in [(sources[0], a), (a, b), (b, a), (a, b)].enumerated() {
                guard let pass = commands.makeComputeCommandEncoder() else { throw SceneDrawingError.invalid("shine pass") }
                pass.setComputePipelineState(shine)
                var stage = UInt32(index)
                uniforms.withUnsafeBytes { pass.setBytes($0.baseAddress!, length: $0.count, index: 0) }
                pass.setBytes(&stage, length: MemoryLayout<UInt32>.stride, index: 1)
                pass.setTexture(pair.0, index: 0)
                pass.setTexture(sources[1], index: 1)
                pass.setTexture(sources[2], index: 2)
                pass.setTexture(pair.1, index: 3)
                pass.dispatchThreads(MTLSize(width: a.width, height: a.height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                pass.endEncoding()
            }
            sources[3] = b
        }
        if length == 1, uniforms[0].x == Self.coarseMode {
            let w = max(1, ceil(destination.width / (4 * CGFloat(uniforms[1].z))))
            let h = max(1, ceil(destination.height / (4 * CGFloat(uniforms[1].w))))
            let reduced = CGRect(x: 0, y: 0, width: w, height: h)
            let a = try buffer(reduced, transient: true)
            let b = try buffer(reduced, transient: true)
            for (index, pair) in [(source, a), (a, b), (b, a)].enumerated() {
                guard let pass = commands.makeComputeCommandEncoder() else { throw SceneDrawingError.invalid("blur pass") }
                pass.setComputePipelineState(quarter)
                var stage = UInt32(index)
                uniforms.withUnsafeBytes { pass.setBytes($0.baseAddress!, length: $0.count, index: 0) }
                pass.setBytes(&stage, length: MemoryLayout<UInt32>.stride, index: 1)
                pass.setTexture(pair.0, index: 0)
                pass.setTexture(pair.1, index: 1)
                pass.dispatchThreads(MTLSize(width: a.width, height: a.height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                pass.endEncoding()
            }
            sources[2] = a
        }
        let blur = uniforms[0].x == Self.blurMode && length == 1
        if blur {
            let scratch = try buffer(destination, transient: true)
            guard let horizontal = commands.makeComputeCommandEncoder() else { throw SceneDrawingError.invalid("blur encoder") }
            horizontal.setComputePipelineState(gaussian)
            uniforms.withUnsafeBytes { horizontal.setBytes($0.baseAddress!, length: $0.count, index: 0) }
            horizontal.setTexture(source, index: 0)
            horizontal.setTexture(scratch, index: 1)
            horizontal.dispatchThreads(MTLSize(width: output.width, height: output.height, depth: 1),
                                       threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            horizontal.endEncoding()
            sources[2] = scratch
        }
        guard let encoder = commands.makeComputeCommandEncoder() else { throw SceneDrawingError.invalid("surface encoder") }
        let state = length > 1 ? (motionOnly ? motion : chain) : (motionOnly ? singleMotion : pipeline)
        encoder.setComputePipelineState(state)
        uniforms.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        for (i, source) in sources.enumerated() { encoder.setTexture(source, index: i) }
        if length > 1 {
            encoder.setBytes(&length, length: MemoryLayout<UInt32>.stride, index: 1)
            for slot in sources.count..<25 { encoder.setTexture(sources[0], index: slot) }
            encoder.setTexture(output, index: 25)
        } else {
            encoder.setTexture(output, index: 4)
        }
        encoder.dispatchThreads(MTLSize(width: output.width, height: output.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        try stream.submit(commands, pixels: allocated - reused)
        for (key, value) in staged { uploads[key] = value }
        cachedMapBytes += stagedBytes
        guard let result = CIImage(mtlTexture: output, options: [.colorSpace: space]) else {
            throw SceneDrawingError.invalid("surface output")
        }
        if let key, let artwork, sourcesByImage[key] == nil, sourcesByImage.count < 128,
           cachedSourceBytes + source.allocatedSize <= 64 * 1024 * 1024 {
            sourcesByImage[key] = (artwork, source)
            cachedSourceBytes += source.allocatedSize
        }
        if stream.active { lastOutput = (result, output) }
        return result
    }

    /// Fixed host arithmetic shared with the bounded fragment evaluator.
    static let blendLibrary = """
    // Arithmetic applies to unassociated colors. Composite the overlap,
    // foreground-only and backdrop-only areas in premultiplied space.
    float3 dodge(float3 a, float3 b) {
        return select(saturate(a / max(1.0-b,0.000001)),float3(1),b >= 1.0);
    }

    float3 hslTransfer(float3 hue, float3 saturation, float3 luminosity) {
        float3 h = saturate(hue), s = saturate(saturation), l = saturate(luminosity);
        float h0 = min(h.r,min(h.g,h.b)), h1 = max(h.r,max(h.g,h.b));
        float s0 = min(s.r,min(s.g,s.b)), s1 = max(s.r,max(s.g,s.b));
        float light = (min(l.r,min(l.g,l.b))+max(l.r,max(l.g,l.b)))*0.5;
        float chroma = (s1-s0) / max(0.000001,1.0-abs(s0+s1-1.0)) * (1.0-abs(2.0*light-1.0));
        float3 pure = h1 == h0 ? float3(1,0,0) : (h-h0)/(h1-h0);
        return light + (pure-0.5)*chroma;
    }

    float3 blendRGB(float3 a, float3 b, int mode) {
        switch (mode) {
            case 1: case 5: return min(a,b);
            case 2: return a*b;
            case 3: return 1.0-dodge(1.0-a,1.0-b);
            case 4: case 20: return max(a+b-1.0,0.0);
            case 6: case 10: return max(a,b);
            case 7: return a+b-a*b;
            case 8: return dodge(a,b);
            case 9: return a+b;
            case 11: return select(2.0*a*b,1.0-2.0*(1.0-a)*(1.0-b),a >= 0.5);
            case 12: return select(a-(1.0-2.0*b)*a*(1.0-a),a+(2.0*b-1.0)*(sqrt(max(a,0.0))-a),b >= 0.5);
            case 13: return select(2.0*a*b,1.0-2.0*(1.0-a)*(1.0-b),b >= 0.5);
            case 14: case 17: {
                float3 vivid = select(1.0-dodge(1.0-a,1.0-2.0*b),dodge(a,2.0*b-1.0),b >= 0.5);
                return mode == 17 ? step(0.5,vivid) : vivid;
            }
            case 15: return saturate(a+2.0*b-1.0);
            case 16: return select(min(a,2.0*b),max(a,2.0*b-1.0),b >= 0.5);
            case 18: return abs(a-b);
            case 19: return a+b-2.0*a*b;
            case 21: return dodge(a*a,b);
            case 22: return dodge(b*b,a);
            case 23: return 1.0-abs(a-b);
            case 24: return (a+b)*0.5;
            case 25: return 1.0-abs(1.0-a-b);
            case 26: return hslTransfer(b,a,a);
            case 27: return hslTransfer(a,b,a);
            case 28: return hslTransfer(b,b,a);
            case 29: return hslTransfer(a,a,b);
            case 30: return b*max(a.r,max(a.g,a.b));
            case 31: return a+b;
            case 32: return a+a*b;
            default: return b;
        }
    }

    """

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    float grain(float2 coord) {
        float3 p = fract(float3(coord.xyx) * float3(0.1031,0.1030,0.0973));
        p += dot(p,p.yzx + 33.33);
        return fract((p.x + p.y) * p.z);
    }

    // VHS alters midtones with spatially correlated noise. Keep its signal
    // separate from the independent, additive film grain operation.
    float4 tapeSample(texture2d<float> source, texture2d<float> noiseMap,
                      float2 uv, float2 extent, constant float4 *u) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        float4 original = source.sample(edge,uv);
        float strength = clamp(u[2].x * u[0].z,-4.0,4.0);
        if (strength == 0 || original.a == 0) return original;
        float amount = saturate(abs(strength));
        float t = u[0].y * u[1].x;
        float width = clamp(u[6].x, 0.0, 8.0);
        float row = floor(uv.y * extent.y / max(1.0, width));
        float2 phase = float2(row, floor(t * u[7].x * 24));
        float wander = (grain(phase) - 0.5) * clamp(u[4].x,-8.0,8.0) * min(width,1.0);
        float2 center = uv + float2(wander * 0.01 * amount, 0.0);
        float2 offset = float2(clamp(u[5].x,-16.0,16.0) * 3.0 * amount / extent.x, 0.0);
        // Distort the signal, keeping the shape of the layer. Each colour
        // channel may come from a texel with different coverage.
        float4 r = source.sample(edge,center+offset);
        float4 g = source.sample(edge,center);
        float4 b = source.sample(edge,center-offset);
        float3 signal = float3(r.r,g.g,b.b) / max(float3(r.a,g.a,b.a), 0.000001f);
        float2 p = uv * extent / max(1.0, abs(u[3].x)*16.0) + floor(t*24.0);
        float2 f = smoothstep(0.0,1.0,fract(p));
        float2 cell = floor(p);
        float noise;
        if (int(u[0].w) & 2) {
            noise = noiseMap.sample(tile,p/128.0).r;
        } else {
            noise = mix(mix(grain(cell),grain(cell+float2(1,0)),f.x),
                        mix(grain(cell+float2(0,1)),grain(cell+1),f.x),f.y);
        }
        float3 levels = saturate(signal);
        signal += (strength * (0.12 * (noise - 0.5) - 0.05)) * levels * (1.0 - levels);
        return float4(signal * original.a, original.a);
    }

    \(blendLibrary)
    \(SynthFilmGrain.source)
    \(SynthTintWave.source)

    float4 composite(float4 base, float4 top, float mode) {
        if (mode == -1) return float4(base.rgb * top.rgb, base.a);
        if (!(mode >= 1 && mode <= 32)) return top + base*(1.0-top.a);
        float3 a = base.rgb / max(base.a,0.000001);
        float3 b = top.rgb / max(top.a,0.000001);
        float3 overlap = blendRGB(a,b,int(mode));
        return float4(base.rgb*(1.0-top.a) + top.rgb*(1.0-base.a) + overlap*(base.a*top.a),
                      top.a + base.a*(1.0-top.a));
    }

    \(SurfaceMotion.source)
    \(SurfaceWater.source)

    bool isWarp(int mode) { return mode <= 4 || mode == 10 || mode == 11 || mode == 21; }

    float2 warpUV(float2 uv, float2 extent, constant float4 *u, texture2d<float> mask,
                  texture2d<float> map, texture2d<float> direction) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        int mode = int(u[0].x), flags = int(u[0].w);
        float t = u[0].y * u[1].x, strength = u[2].x * u[0].z;
        float weight = (flags & 1) ? saturate(mask.sample(edge, uv).r) : 1;
        float2 v = float2(cos(u[4].x), sin(u[4].x));
        float2 aspect = float2(extent.y / extent.x,1);
        float2 shift = 0;
        if (mode <= 3) {
            if (mode != 1 && weight == 0) return uv;
            shift = paintedMotion(uv, extent, u, mask, map, v, strength);
            if (mode == 1) weight = 1;
        } else if (mode == 4) {
            if ((flags & 2) != 0) {
                float2 normal = waterNormal(uv,extent,u,map).xy;
                shift = float2(normal.x,-normal.y) * (strength * strength);
            } else {
                // A loose scene may not include the normal field.
                float2 p = uv * float2(1,u[6].x) * u[3].x;
                shift = sin(p * 40 + t) * strength * aspect * 0.035f;
            }
        } else if (mode == 11) {
            shift = u[6].xy;
        } else if (mode == 10) {
            float2 p = (uv-u[4].xy) / aspect;
            float falloff = 1 - smoothstep(0.0,max(0.001,u[3].x),length(p));
            float angle = (u[5].x + strength * sin(t+u[6].x)) * falloff;
            shift = (float2(p.x*cos(angle)-p.y*sin(angle),p.x*sin(angle)+p.y*cos(angle))-p) * aspect;
        } else if (mode == 21) {
            float2 radial = uv - 0.5;
            if (!(flags & 2)) {
                // A painted mask without a depth texture is a flat plane.
                // Keep the radial framing and its masked displacement. There
                // is no relief for the cursor to move or the ray to trace.
                if (!(flags & 1) || u[4].x < 0.5f) return uv;
                float sensitivity = clamp(u[1].x, 0.0f, 10.0f);
                float zoom = 1.0f / (1.0f + 0.2f * sensitivity);
                return 0.5f + radial * (zoom + u[2].xy * (0.1f * sensitivity * saturate(sensitivity) * weight));
            }
            // The parallax pointer already carries the camera's Y convention.
            // Its full travel spans half a unit around the optical center.
            float2 eye = (u[11].xy - 0.5f) * 0.5f;
            if (u[4].x < 0.5) {
                shift = (eye - radial) * u[2].xy * 0.08 * (2 * map.sample(edge,uv).r - 1);
            } else {
                // Center is a depth plane. A centered eye still sees perspective,
                // but changing the plane must never translate the whole image.
                float sensitivity = clamp(u[1].x, -10.0f, 10.0f);
                float blend = sensitivity < 0 ? 1 : saturate(sensitivity);
                float2 axis = 0.1 * u[2].xy;
                float2 lateral = eye * (sensitivity < 0 ? 1 : -1) * mix(1.0f, sensitivity, blend);
                // Reversed depth moves samples inward. Preserve the camera's
                // framing instead of cropping the image a second time.
                float margin = 0.2f * max(0.0f, sensitivity);
                float2 start = 0.5 + radial / (1 + margin) - axis * lateral * u[3].x;
                float2 ray = axis * weight * (lateral + radial * (sensitivity * blend));
                // Walk from the nearest plane to the first crossing. Interpolate
                // inside the last interval so shallow gradients do not form steps.
                int steps = u[4].x >= 1.5 ? 64 : 24;
                float gap = 1 - saturate(map.sample(edge,start).r);
                float distance = 0;
                for (int i = 1; i <= steps && gap > 0; ++i) {
                    float next = float(i) / float(steps);
                    float remaining = 1 - next - saturate(map.sample(edge,start + ray * next).r);
                    distance = remaining > 0 ? next : mix(distance, next, gap / (gap - remaining));
                    gap = remaining;
                }
                float2 hit = start + ray * distance;
                return all(isfinite(hit)) ? hit : uv;
            }
        }
        float2 mapped = uv + shift * weight;
        return all(isfinite(mapped)) ? mapped : uv;
    }

    // Scale counts repeats of a fine grain field across the image, not
    // the width of a square pixel block. Keep the field isotropic.
    float3 filmSignal(float2 uv, float2 extent, constant float4 *u, texture2d<float> map) {
        constexpr sampler repeatNoise(coord::normalized, address::repeat, filter::linear);
        float2 density = float2(extent.x / extent.y, 1) * clamp(u[3].x, 0.001f, 1024.0f);
        float frame = floor(u[0].y * u[1].x * 24);
        float2 pos = uv * density + fract(float2(0.321f, 0.759f) * frame);
        // Shape the product of two noise fields before centering. Raising
        // signed, centered noise to a power loses the exposure change at
        // high exponents on full-screen film overlays.
        float2 second = pos * 0.5f + float2(0.25f, 0.75f);
        float3 signal, detail;
        if (int(u[0].w) & 2) {
            signal = map.sample(repeatNoise, pos).rgb;
            detail = map.sample(repeatNoise, second).rgb;
        } else {
            float2 cell = floor(pos * 256);
            signal = float3(grain(cell), grain(cell + 137), grain(cell - 231));
            float2 coarse = floor(second * 256);
            detail = float3(grain(coarse), grain(coarse + 137), grain(coarse - 231));
        }
        if (u[5].x > 0.5f) {
            float3 luma(0.299f, 0.587f, 0.114f);
            signal = float3(dot(signal, luma));
            detail = float3(dot(detail, luma));
        }
        return pow(saturate(signal * detail), float3(clamp(u[4].x, 0.01f, 16.0f))) - 0.5f;
    }

    float4 pointColor(float2 uv, float2 extent, float4 base, constant float4 *u,
                      texture2d<float> mask, texture2d<float> map) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        int mode = int(u[0].x), flags = int(u[0].w);
        float t = u[0].y * u[1].x, strength = u[2].x * u[0].z;
        float weight = (flags & 1) ? saturate(mask.sample(edge, uv).r) : 1;
        float4 result = base;
        if (mode == 26) {
            float coverage = saturate(strength) * weight;
            if (u[4].y > 0) return base * coverage;
            float3 tinted = blendRGB(base.rgb / max(base.a,0.000001),u[3].xyz,int(u[4].x));
            return float4(mix(base.rgb,base.a*tinted,coverage),base.a);
        } else if (mode == 13) {
            result.rgb += filmSignal(uv, extent, u, map) * (strength * 0.5f * result.a);
        } else if (mode == 6) {
            float noise = (flags & 2) ? map.sample(tile,uv + u[0].y*u[11].x).r : 0;
            float wave = 0.5 + 0.5 * sin(t + u[4].x + noise * u[10].x);
            float level = pow(saturate(wave),clamp(u[5].x,0.01,16.0));
            float pulse = mix(u[3].x,u[3].y,level);
            if (u[9].x != 0) result.rgb *= mix(u[6].rgb,u[7].rgb,level);
            if (u[8].x != 0) result *= saturate(pulse);

            weight *= saturate(strength);
        } else if (mode == 20) {
            float dist = distance(base.rgb / max(0.0001,base.a),u[3].xyz);
            result *= smoothstep(u[1].x,u[1].x+max(0.001,u[4].x),dist);
            weight *= saturate(strength);
        }
        return mix(base, result, saturate(weight));
    }

    // A single warp never needs to bind 24 map slots or loop through a
    // dynamic array. Small puppets can have dozens of these draws.
    kernel void singleMotion(texture2d<float> source [[texture(0)]], texture2d<float> mask [[texture(1)]],
                             texture2d<float> map [[texture(2)]], texture2d<float> direction [[texture(3)]],
                             texture2d<float, access::write> dest [[texture(4)]],
                             constant float4 *values [[buffer(0)]], uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 extent = float2(dest.get_width(), dest.get_height());
        float2 uv = (float2(xy) + 0.5f) / extent;
        float4 color = source.sample(edge,warpUV(uv,extent,values,mask,map,direction));
        dest.write(all(isfinite(color)) ? clamp(color,0.0f,64.0f) : source.sample(edge,uv),xy);
    }

    // Pure displacement chains require a single source sample. Avoid
    // reserving the color kernel's per-pixel stack of eight positions.
    kernel void surfaceMotion(texture2d<float> source [[texture(0)]],
                              array<texture2d<float>, 24> maps [[texture(1)]],
                              texture2d<float, access::write> dest [[texture(25)]],
                              constant float4 *values [[buffer(0)]], constant uint &length [[buffer(1)]],
                              uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 extent = float2(dest.get_width(), dest.get_height());
        float2 uv = (float2(xy) + 0.5f) / extent;
        bool paint = int(values[0].x) == 26;
        for (int i=int(length)-1; i>=int(paint); --i) {
            uv = warpUV(uv, extent, values + 12*i, maps[3*i], maps[3*i+1], maps[3*i+2]);
            uv = clamp(uv, 0.5f/extent, 1-0.5f/extent);
        }
        float4 color = source.sample(edge,uv);
        if (paint) {
            float4 mixed = pointColor(uv,extent,color,values,maps[0],maps[1]);
            if (all(isfinite(mixed))) color = clamp(mixed,0.0f,64.0f);
        }
        dest.write(color,xy);
    }

    // These operators read the original and a second location. Evaluate
    // both at the position requested by the downstream displacement.
    float4 spatial(float2 uv, texture2d<float> source, texture2d<float> mask, texture2d<float> map,
                   constant float4 *u, float4 base) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        int mode = int(u[0].x), flags = int(u[0].w);
        float t = u[0].y * u[1].x, strength = u[2].x * u[0].z;
        float4 matte = (flags & 1) ? mask.sample(edge, uv) : float4(1);
        float weight = saturate(matte.r);
        float4 result = base;
        if (mode == 5) {
            // Like shake, the painted vector uses an upper-left origin.
            float2 flow = (flags & 1) ? (surfaceVector(matte, flags) - 0.498f) * float2(2,-2) : float2(0);
            float2 travel = flow * (0.1f * strength);
            result = flowPair(source,uv,travel,u[5].xyz);
            if (flags & 2) {
                float2 noiseUV = float2(uv.x,uv.y - 1) * u[3].x;
                float amount = smoothstep(0.2f,0.8f,map.sample(tile,noiseUV).r);
                result = mix(result,flowPair(source,uv,travel,u[6].xyz),amount);
            }
            weight = saturate(length(flow));
        } else {
            // Corners define the destination quad in top-origin editor UVs.
            float2 p = float2(uv.x,1-uv.y);
            if (u[5].y > 0 && projectSurface(p,u) && all(p >= 0) && all(p <= 1))
                result = source.sample(edge, float2(p.x,1-p.y));
            else result = float4(0);
        }
        return mix(base, result, saturate(weight));
    }

    // Work backward through sampling coordinates, then forward through
    // pixel-local color operations. Never retain an intermediate texture.
    kernel void surfaceChain(texture2d<float> source [[texture(0)]],
                             array<texture2d<float>, 24> maps [[texture(1)]],
                             texture2d<float, access::write> dest [[texture(25)]],
                             constant float4 *values [[buffer(0)]], constant uint &length [[buffer(1)]],
                             uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 extent = float2(dest.get_width(), dest.get_height());
        float2 uv = (float2(xy) + 0.5) / extent;
        float2 positions[8];
        for (int i=int(length)-1; i>=0; --i) {
            positions[i] = uv;
            constant float4 *u = values + 12*i;
            if (int(u[0].x) == 7) {
                uv = fract(uv * u[3].xy + float2(u[1].x, u[2].x));
            } else if (isWarp(int(u[0].x))) {
                uv = clamp(warpUV(uv,extent,u,maps[3*i],maps[3*i+1],maps[3*i+2]),0.5/extent,1-0.5/extent);
            }
        }
        float4 color = source.sample(edge,uv);
        for (uint i=0; i<length; ++i) {
            constant float4 *u = values + 12*i;
            if (i == 0 && int(u[0].x) == 1 && (int(u[0].w) & 4)) {
                float2 position = warpUV(positions[0],extent,u,maps[0],maps[1],maps[2]);
                float coverage = saturate(maps[2].sample(edge,position).r);
                color = mix(source.sample(edge,positions[0]), source.sample(edge,position), coverage);
            } else if (i == 0 && (int(u[0].x) == 5 || int(u[0].x) == 14)) {
                float4 mixed = spatial(uv,source,maps[0],maps[1],u,color);
                if (all(isfinite(mixed))) color = clamp(mixed,0.0f,64.0f);
            } else if (i == 0 && int(u[0].x) == 12) {
                float4 vhs = tapeSample(source,maps[1],uv,extent,u);
                float weight = (int(u[0].w) & 1) ? saturate(maps[0].sample(edge,uv).r) : 1;
                color = mix(color, vhs, weight);
            } else if (!isWarp(int(u[0].x)) && int(u[0].x) != 7) {
                float4 changed = pointColor(positions[i],extent,color,u,maps[3*i],maps[3*i+1]);
                if (all(isfinite(changed))) color = clamp(changed,0.0,64.0);
            }
        }
        dest.write(color,xy);
    }

    kernel void shinePass(texture2d<float> input [[texture(0)]], texture2d<float> mask [[texture(1)]],
                          texture2d<float> noise [[texture(2)]], texture2d<float, access::write> target [[texture(3)]],
                          constant float4 *u [[buffer(0)]], constant uint &stage [[buffer(1)]],
                          uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        float2 size = float2(target.get_width(), target.get_height());
        float2 uv = (float2(xy) + 0.5) / size;
        bool godRays = int(u[0].x) == 9;
        float4 light = 0;
        if (stage == 0) {
            int flags = int(u[0].w);
            float4 pixel = input.sample(edge, uv);
            float threshold = saturate(u[7].x);
            float matte = (flags & 1) ? saturate(mask.sample(edge, uv).r) : 1;
            float modulation = 1;
            if ((flags & 2) && u[8].x > 0) {
                float2 coord = uv * u[9].x + u[0].y * u[1].x * float2(1, -1);
                float field = noise.sample(tile, coord).r;
                float amount = clamp(u[8].x, 0.0f, 2.0f);
                if (godRays) {
                    // Crossed cloud samples produce broad gaps in the
                    // light. At zero amount the field is entirely transparent
                    // to the rays regardless of the softness setting.
                    float cover = field * noise.sample(tile, -coord.yx).r;
                    modulation = smoothstep(0.5f-u[11].y, 0.5f+u[11].y, mix(1.0f, cover, amount));
                } else {
                    modulation = max(0.0f, mix(1.0f, field, amount));
                }
            }
            if (godRays) {
                // Bright regions cast their own color. A threshold gates the
                // whole sample so saturated blues do not cast white rays.
                float luma = dot(pixel.rgb, float3(0.2126, 0.7152, 0.0722));
                if (luma > threshold) light = pixel * (matte * modulation);
            } else {
                float peak = max(pixel.r, max(pixel.g, pixel.b)) / max(pixel.a, 0.0001f);
                light.r = saturate((peak - threshold) / max(1 - threshold, 0.0001f)) * pixel.a * matte * modulation;
            }
        } else if (stage == 1) {
            float2 path;
            if (godRays) {
                // In author coordinates the center is top-origin and the
                // direction is measured clockwise from up. Integrate back
                // from this pixel to the points that could illuminate it.
                float2 center = float2(u[5].x, 1-u[5].y);
                float2 axis = -0.5f * float2(sin(u[4].x), cos(u[4].x));
                path = (u[11].x == 1 ? axis : center - uv) * u[3].x;
            } else {
                float angle = u[4].x + u[0].y * u[10].x;
                path = float2(cos(angle), sin(angle)) * (u[3].x * size.y) / size;
            }
            for (int i = 0; i < 16; ++i) {
                light += input.sample(edge, uv + path * (float(i) / 16)) * (16 - i);
            }
            // The triangular weights sum to 136. A uniform god-ray field
            // reaches full coverage at two thirds of the intensity slider.
            light *= u[2].x * u[0].z * (godRays ? 1.5f : 1.0f) / 136.0f;
        } else {
            float2 blur = godRays ? u[10].xy : u[5].xy;
            float2 step = (stage == 2 ? float2(blur.x,0) : float2(0,blur.y)) / size;
            // Binomial filter using bilinear pairs on each side of the center.
            light = input.sample(edge,uv) * 70;
            for (float direction = -1; direction <= 1; direction += 2) {
                light += input.sample(edge,uv + direction * step * (4.0f/3.0f)) * 84;
                light += input.sample(edge,uv + direction * step * (28.0f/9.0f)) * 9;
            }
            light /= 256;
        }
        target.write(all(isfinite(light)) ? clamp(light, 0.0f, 64.0f) : float4(0), xy);
    }

    \(MetalLayerFilters.source)

    \(MetalLightShafts.source)

    kernel void surface(texture2d<float> source [[texture(0)]], texture2d<float> mask [[texture(1)]],
                        texture2d<float> map [[texture(2)]], texture2d<float> direction [[texture(3)]],
                        texture2d<float, access::write> dest [[texture(4)]],
                        constant float4 *u [[buffer(0)]], uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        float2 extent = float2(dest.get_width(), dest.get_height());
        float2 uv = (float2(xy) + 0.5) / extent;
        float4 base = source.sample(edge, uv);
        int mode = int(u[0].x), flags = int(u[0].w);
        float t = u[0].y * u[1].x, strength = u[2].x * u[0].z;
        float4 matte = (flags & 1) ? mask.sample(edge, uv) : float4(1);
        float weight = saturate(matte.r);
        float2 v = float2(cos(u[4].x), sin(u[4].x));
        float2 aspect = float2(extent.y / extent.x,1);
        float2 shift = 0;
        float4 result = base;
        if (mode == 33) {
            // Map projected radius back to the angle on a hemisphere.
            // The authored disk spans the layer in UV space, so rectangular
            // targets must not apply a pixel aspect correction here.
            float2 center = float2(u[1].x, 1-u[1].y);
            float2 delta = uv - center;
            float radius = 2 * length(delta) / max(0.00001f, u[3].x);
            if (radius > 0 && radius < 1 && strength != 0) {
                float ratio = asin(radius) * (2.0f / M_PI_F) / radius;
                result = source.sample(edge, uv + delta * ((ratio-1) * clamp(strength,-1.0f,1.0f)));
            }
        } else if (mode == 32 && base.a > 0) {
            float2 point = float2(uv.x, 1 - uv.y);
            float2 scale = float2(extent.x / extent.y, 1);
            float2 axis = u[1].xy;
            float2 field = scale * (point * u[2].x - 0.5f) + u[1].zw;
            float2 radial = field - axis;
            float radius = length(radial);
            float angle = atan2(radial.y, radial.x);
            float modulation = sin(2*angle + axis.x) * 4 - cos(3*angle + axis.y);
            float noise = grain(floor(point * extent));
            float flicker = grain(float2(modulation,0));
            if (u[4].z != 0) {
                float2 texel = 1.0f / float2(map.get_width(), map.get_height());
                noise = map.sample(tile, point * texel * float2(1,-1)).r;
                flicker = map.sample(tile, float2(modulation * texel.x,0)).r;
            }
            float halo = (1.8f + 0.1f * sin(16*flicker) + 0.1f * sqrt(radius));
            float3 energy = float3(halo * u[2].z / (1 + radius * u[2].y));
            if (u[2].w > 0) {
                // Broad chromatic ghost, two internal reflections and a
                // smaller spot on the same side as the light source.
                float depth = length(field);
                float2 film = field * depth;
                float2 focus = field * (1.5f - 0.5f * depth);
                for (int c = 0; c < 3; ++c) {
                    float dispersion = 0.05f * (c - 1);
                    float2 ray = film + axis * (0.85f + dispersion);
                    float haze = (0.23f - 0.02f * c) / (1 + 32 * dot(ray,ray));
                    float disc = length(focus + axis * (0.45f + dispersion));
                    float inner = length(focus - axis * (0.325f + dispersion/2));
                    energy[c] += haze + 0.05f * (1 - smoothstep(0.0f,0.16f,disc))
                                      + 0.04f * (1 - smoothstep(0.0f,0.07f,inner));
                }
            }
            float3 light = u[3].rgb * float3(1.4f,1.2f,1) * energy - 0.015f * noise;
            float total = dot(light,float3(1));
            light = mix(light,float3(total * 0.5f,0,0),saturate(0.1f * total));
            // Limit the optical contribution before subsequent color
            // effects. A blown red highlight must not wrap to cyan.
            float3 glow = blendRGB(mix(light,base.rgb/base.a,base.a),light,int(u[4].y));
            result.rgb = clamp(base.a * glow,0.0f,max(base.rgb,float3(base.a)));
            weight = u[4].x;
        } else if (mode == 29) {
            result = nitroSample(base, map, uv, u);
            weight = dot(matte.rgb,float3(0.2126,0.7152,0.0722)) * u[5].z;
        } else if (mode == 31) {
            result = combineBlur(base, map, uv, extent, u);
        } else if (mode == 30) {
            result = blurred(map, uv, float2(0, 1/extent.y), u);
        } else if (mode == 5 || mode == 14) {
            result = spatial(uv,source,mask,map,u,base);
            weight = 1;
        } else if (mode == 7) {
            constexpr sampler point(coord::normalized, address::repeat, filter::nearest);
            float2 p = uv * u[3].xy + float2(u[1].x, u[2].x);
            result = u[3].z > 0 ? source.sample(point,p) : source.sample(tile,p);
        } else if (mode == 8) {
            float3 glow = direction.sample(edge, uv).r * u[6].rgb;
            // Shine belongs to the source matte. Saturate the added light,
            // leaving any extended-range base colors intact.
            result.rgb += min(glow * base.a, max(float3(0), base.a - base.rgb));
            weight = 1;
        } else if (mode == 9) {
            float4 ray = direction.sample(edge, uv);
            // The cast color and its coverage are blurred together. Tint
            // the light before blending it once through that coverage.
            result.rgb += min(ray.rgb * u[6].rgb, max(float3(0), 1-base.rgb)) * ray.a;
            result.a = base.a + (1-base.a) * ray.a;
            weight = 1;
        } else if (mode == 12) {
            result = tapeSample(source,map,uv,extent,u);
        } else if (mode == 13) {
            result.rgb += filmSignal(uv, extent, u, map) * (strength * 0.5f * result.a);
        } else if (mode == 28) {
            result.rgb = sampledTint(map, u, uv, aspect.x, base.rgb);
            weight = 1;
        } else if (mode == 27) {
            result = sampledGrain(source, map, u, uv, extent.x / extent.y, base, weight);
            weight = 1;
        } else if (mode == 15 || mode == 16) {
            float2 local = (uv - 0.5 - u[5].xy) / max(abs(u[6].xy),float2(0.001));
            float2 sampleAt = float2(dot(local,float2(v.x,-v.y)),dot(local,v.yx)) + 0.5;
            float4 other = map.sample(edge,sampleAt);
            if (mode == 15) {
                float radius = max(0.001,abs(u[1].x));
                float d = length((uv - u[11].xy)/aspect) / radius;
                weight *= 1 - smoothstep(0.0,1.0,pow(saturate(d),clamp(u[7].x,0.01,32.0)));
            }
            float4 overlay = float4(other.rgb * strength,other.a);
            if (u[9].x > 0) {
                result = composite(base, overlay, u[8].x);
            } else {
                float4 opaque = float4(base.rgb / max(0.000001f, base.a), 1);
                result = composite(opaque, overlay, u[8].x) * base.a;
            }
            weight *= saturate(u[3].x);
        } else if (mode == 22 && base.a > 0 && weight > 0) {
            float2 local = float2(uv.x, 1 - uv.y);
            bool inside = u[5].y == 0 || (projectSurface(local, u) && all(local >= 0) && all(local <= 1));
            if (inside && u[11].w > 0) {
                // Pattern coordinates start at the top of the layer. All
                // four independent media fields wrap in the same space.
                float2 cell = local * float2(extent.x / extent.y, 1) * u[3].x;
                float clock = t + u[9].x;
                float2 scan = float2(1,-1);
                float2 drift = (cell * 0.05f + clock * 0.01f) * scan;
                float2 travel = float2(map.sample(tile, drift).b, direction.sample(tile, drift).b);
                float2 fine = direction.sample(tile, (cell / 50 + float2(clock / 200,0)) * scan).rg;
                float2 coarse = direction.sample(tile, (cell * 0.0333f + float2(0,clock * 0.004111f)) * scan).rg;
                float2 mixField = direction.sample(tile, (cell * 0.01333f + clock * 0.003777f) * scan).rg;
                float2 displaced = (cell + u[7].x * (2 * travel - 1 + (fine + coarse - 1) / 20)) * scan;
                float2 center = map.sample(tile,displaced).rg;
                float2 split = float2(u[8].x * 0.01f,0);
                float3 peaks = float3(map.sample(tile,displaced - split).r,center.r,map.sample(tile,displaced + split).r);
                peaks = mix(peaks,float3(center.g),saturate(u[11].x));
                float scatter = center.g * u[5].x;
                float pigment = mixField.x;
                float coverage;
                float3 light;
                if (u[11].y > 0.5f) {
                    float edge = max(0.3f, pigment + 1 - 2 * travel.x);
                    float gap = peaks.g - edge;
                    float sparks = step(0.3f,direction.sample(tile,drift).r * peaks.g);
                    coverage = smoothstep(0.0f,0.001f,gap) + sparks * smoothstep(0.0f,0.001f,-gap) + scatter;
                    light = mix(u[4].rgb,u[6].rgb,smoothstep(0.0f,0.5f,pigment));
                } else {
                    float lo = pigment * 0.8f;
                    float hi = max(lo + 0.00001f, 1 - mixField.y * 0.2f);
                    coverage = smoothstep(lo,hi,scatter + dot(peaks,float3(1.0f/3)));
                    light = peaks * mix(u[4].rgb,u[6].rgb,pigment);
                }
                result.rgb = base.a * blendRGB(base.rgb/base.a,light * strength,int(clamp(u[11].z,0.0f,32.0f)));
                weight *= saturate(coverage) * saturate(u[10].x);
            } else if (inside) {
                // Standalone scenes may omit the shared pattern library.
                // Derive ridges from the gap between the two nearest
                // jittered cell centers instead of a regular wave grid.
                float2 p = local / aspect * (10 * clamp(u[3].x,0.01f,128.0f));
                float phase = t + u[9].x;
                p += 0.25f * clamp(u[7].x,-16.0f,16.0f) * sin(p.yx + phase);
                float2 best = float2(8);
                for (int iy = -1; iy <= 1; ++iy) {
                    for (int ix = -1; ix <= 1; ++ix) {
                        float2 cell = floor(p) + float2(ix,iy);
                        float seed = grain(cell);
                        float2 delta = cell + 0.5f + 0.4f * sin(float2(seed,grain(cell+47)) * 6.28f + phase) - p;
                        float d = dot(delta,delta);
                        best = float2(min(d,best.x),min(best.y,max(d,best.x)));
                    }
                }
                float ridge = sqrt(best.y) - sqrt(best.x);
                float3 spread = ridge + float3(-0.012,0,0.012) * u[8].x;
                float3 core = exp(-mix(180.0f,36.0f,saturate(u[11].x)) * spread * spread);
                float halo = exp(-9.0f * ridge * ridge) * saturate(u[5].x);
                float3 light = core * u[4].rgb + halo * u[6].rgb;
                result.rgb += max(0.0f, base.a - base.rgb) * light * max(strength,0.0f);
                weight *= saturate(u[10].x);
            }
        } else if (mode == 17 || mode == 18) {
            float2 p = uv * u[3].xy + u[1].xy * u[0].y * 0.1;
            float value = 0;
            if (flags & 2) {
                value = 0.6*map.sample(tile,p).r + 0.4*map.sample(tile,p*1.73 - 0.2*t).r;
            } else {
                float amplitude = 0.53;
                for (int oct=0; oct<4; oct++) {
                    float2 q = p*4, corner = floor(q), f=smoothstep(0.0,1.0,fract(q));
                    float a = mix(grain(corner),grain(corner+float2(1,0)),f.x);
                    float b = mix(grain(corner+float2(0,1)),grain(corner+1),f.x);
                    value += amplitude*mix(a,b,f.y);
                    p = p * 2.17 + 0.13*t;
                    amplitude *= 0.5;
                }
            }
            if (mode == 18) value *= (1.0-uv.y) + u[8].x*sin(uv.x*12+t);
            float fade = max(0.001,u[9].x);
            // The cloud field controls both its shade and its coverage.
            // Threshold and softness operate on squared noise intensity.
            float field = saturate(value) * saturate(value);
            float edgeStart = u[6].x;
            float width = mode == 17 ? fade : max(0.001,u[7].x);
            float amount = smoothstep(edgeStart,edgeStart+width,field);
            float3 light = mix(u[4].rgb,u[5].rgb,mode == 17 ? saturate(value) : amount);
            if (mode == 17 && u[11].x != 0) light *= field;
            result = composite(base, float4(light,1), u[10].x);
            float opacity = amount*saturate(strength);
            if (mode == 17 && u[11].y != 0) result = mix(base,result,opacity) * opacity;
            else weight *= opacity;
        } else if (mode == 19) {
            result = reflectedSurface(uv, base, source, u, weight * saturate(strength));
            weight = 1;
        }
        if (mode == 23) {
            float2 ratio = float2(max(0.001,abs(u[6].x)) * aspect.x, 1);
            float2 p = (uv-u[5].xy)/ratio;
            float radius = abs(u[3].x), feather = max(abs(u[7].x),0.0001);
            float angle = -6.2831853*(t + u[2].x) - u[4].x;
            float2 q = float2(p.x*cos(angle)-p.y*sin(angle),p.x*sin(angle)+p.y*cos(angle));
            weight *= 1-smoothstep(max(0.0,radius-feather),radius+feather,length(p));
            result = source.sample(edge,u[5].xy + ratio*q);
        }
        if (mode == 25) {
            // Invert the authored bilinear quadrilateral with a bounded
            // Newton solve. Degenerate or outside points have zero coverage.
            float2 corner = u[3].xy, x = u[4].xy-corner, y = u[6].xy-corner;
            float2 crossTerm = u[5].xy - x - y - corner;
            float2 q = float2(0.5);
            bool valid = true;
            for (int j=0; j<5; ++j) {
                float2 residual = corner + q.x*x + q.y*y + q.x*q.y*crossTerm - float2(uv.x, 1-uv.y);
                float2 dx = x + q.y*crossTerm, dy = y + q.x*crossTerm;
                float det = dx.x*dy.y - dx.y*dy.x;
                if (abs(det)<0.000001) { valid = false; break; }
                q -= float2(residual.x*dy.y - residual.y*dy.x, dx.x*residual.y-dx.y*residual.x)/det;
            }
            if (valid && all(q >= 0) && all(q <= 1)) {
                float4 shaft = lightShaft(q,t,u,map);
                // A direct layer already carries coverage in its RGB. The
                // image effect illuminates the existing layer inside its matte.
                result = u[11].w > 0 || base.a == 0
                    ? shaft + base * (1-shaft.a)
                    : float4(base.rgb + shaft.rgb * base.a, base.a);
            }
        }
        if (mode == 24) {
            float2 p = uv-u[3].xy;
            float amount = pow(saturate(length(p)*2),clamp(u[1].x,0.001,16.0));
            float2 offset = p * amount * strength * 0.025;
            result.r = source.sample(edge,uv+offset).r;
            result.b = source.sample(edge,uv-offset).b;
        }
        if (isWarp(mode)) {
            float2 position = warpUV(uv, extent, u, mask, map, direction);
            result = source.sample(edge,position);
            if (mode == 4 && (flags & 2) && u[7].x != 0) {
                float2 normal = waterNormal(uv,extent,u,map).xy;
                result.rgb += result.a * waterHighlight(uv,normal,u);
            }
            weight = mode == 1 && (flags & 4) ? direction.sample(edge,position).r : 1;
        } else if (mode == 6 || mode == 20 || mode == 26) {
            result = pointColor(uv, extent, base, u, mask, map);
            weight = 1;
        }
        float4 pixel = mix(base,result,saturate(weight));
        dest.write(all(isfinite(pixel)) ? clamp(pixel,0.0,64.0) : base, xy);
    }
    """
}
