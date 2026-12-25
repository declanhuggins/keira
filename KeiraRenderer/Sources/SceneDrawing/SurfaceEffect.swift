// SPDX-License-Identifier: MIT
import CoreImage
import Metal
import SceneInput

/// Fixed operators for exported image passes. Neither the shader nor the
/// dispatch dimensions come from a wallpaper program. The input is always
/// a bounded, finite frame and only validated local textures reach Metal.
/// Share the immutable pass description across layer copies. Inline copies
/// of all optional tracks can exhaust the project-switch worker's stack.
final class SurfaceEffect {
    enum Kind: UInt32 {
        case shake = 1, waterwaves, foliagesway, waterripple, waterflow, pulse, scroll, shine
        case godrays, twirl, iris, vhs, filmgrain, perspective
        case xray, blend, clouds, fire, reflection, colorkey, depthparallax, watercaustics, spin, fringe, shafts, paint
        case sampledGrain, sampledTint
        // Modes 29 through 32 are renderer-internal passes.
        case fisheye = 33, cloudmotion
        case shimmer = 39
        case gradientBlend = 35
        case wateroverlay = 36
        case glitter = 38
        case depthshimmer = 37

        static let names: [String: Kind] = [
            "glitter": .glitter,
            "shake": .shake, "waterwaves": .waterwaves, "foliagesway": .foliagesway,
            "waterripple": .waterripple, "waterflow": .waterflow, "pulse": .pulse,
            "scroll": .scroll, "shine": .shine, "godrays": .godrays, "lightshafts": .shafts, "twirl": .twirl,
            "iris": .iris, "vhs": .vhs, "filmgrain": .filmgrain, "perspective": .perspective,
            "xray": .xray, "blend": .blend, "clouds": .clouds, "fire": .fire, "reflection": .reflection,
            "caustics": .watercaustics, "shimmer": .shimmer,
            "colorkey": .colorkey, "depthparallax": .depthparallax, "watercaustics": .watercaustics,
            "cloudmotion": .cloudmotion, "spin": .spin, "chromaticaberration": .fringe,
            "wateroverlay": .wateroverlay, "depthshimmer": .depthshimmer
        ]
    }

    let referenceID: Int?
    private let operation: Kind
    private var tapeGrayscale: Track?
    let renderer: SurfaceRenderer
    private let mask: Texture?
    private let map: Texture?
    private let directionMask: Texture?
    private let inputs: [Track]
    private let audio: Track?
    private var pulseAudio: PulseAudio?
    private var pulseTiming = PulseTiming.current
    private var pulseBlend: Float = 9
    private var legacyPulseOpacity = false
    private var writeCloudAlpha: Track?
    private var causticStyle: (mode: Track, blend: Track)?
    private var gradientEdge: Track?
    private var spinNoise: (enabled: Track, speed: Track, amount: Track, friction: Track)?
    private var shimmerBlend: Float?
    private var flowStyle = SurfaceWater.FlowStyle.feathered
    private var projectionCorners: [Track]?
    private var rayNoiseSoftness: Track?
    private var rayOptions: SIMD4<Float>?
    private var shineMask: ShineMask?
    private var rayBlurRadius: Float = 0
    private var wavePerspective: Track?
    private var shaftRadius: Track?
    private var shaftExponent: Track?
    private var shaftStyle: (mode: Int, corner: Int, softness: Track, frequency: Track, linearCoverage: Bool)?
    private var shaftArc: (start: Track, end: Track)?
    private(set) var directLight = false
    private let frequencies: (Double, Double)
    var usesSpectrum: Bool { audio != nil }
    var isStatic: Bool {
        if let noise = spinNoise, !noise.enabled.isConstant || noise.enabled.at(0).x != 0 { return false }
        if operation == .pulse, map != nil, inputs[9].at(0).x != 0, inputs[10].at(0).x != 0 { return false }
        if operation == .wateroverlay, inputs[1].isConstant, inputs[1].at(0).x <= 0 { return true }
        if operation == .sampledGrain { return inputs[4].isConstant && inputs[4].at(0).x <= 0 }
        if operation == .xray || operation == .depthparallax { return false }
        if operation == .clouds, inputs[0].at(0).y != 0 { return false }
        if let causticStyle, !causticStyle.mode.isConstant || !causticStyle.blend.isConstant { return false }
        if rayNoiseSoftness?.isConstant == false { return false }
        if wavePerspective?.isConstant == false { return false }
        if operation == .shine, inputs[9].at(0).x != 0 { return false }
        if gradientEdge?.isConstant == false { return false }
        if projectionCorners?.allSatisfy(\.isConstant) == false { return false }
        if shaftRadius?.isConstant == false || shaftExponent?.isConstant == false { return false }
        if shaftStyle?.softness.isConstant == false || shaftStyle?.frequency.isConstant == false { return false }
        if shaftArc?.start.isConstant == false || shaftArc?.end.isConstant == false { return false }
        if operation == .waterwaves, inputs[4].at(0).x != 0 && inputs[6].at(0).x != 0 { return false }
        if operation == .waterripple, map != nil, inputs[4].at(0).x != 0 { return false }
        return inputs.allSatisfy(\.isConstant) && writeCloudAlpha?.isConstant != false && mask?.isAnimated != true && map?.isAnimated != true &&
            directionMask?.isAnimated != true && !usesSpectrum &&
            ([.perspective, .reflection, .blend, .gradientBlend, .colorkey, .fringe, .fisheye, .paint].contains(operation) || (operation != .filmgrain && operation != .vhs && inputs[0].at(0).x == 0 &&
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
        if kind == .wateroverlay { try WaterOverlay.validate(passes) }
        if kind == .depthshimmer { shimmerBlend = try DepthShimmer.validate(passes, bindings: bindings) }
        var parameters = Object(), combos = Object()
        var textures: [Int: Texture] = [:]
        var missingPulseNoise: SharedFieldError?
        var missingRayNoise: SharedFieldError?
        var layerID: Int?
        var neutralWhite = false
        var rippleNormalFirst = false
        let ray = kind == .shine || kind == .godrays
        let stages = try kind == .glitter ? [SurfaceGlitter.layout(passes)] : passes
        for (index, pass) in stages.enumerated() {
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
                if i == 1, kind == .xray || kind == .blend || kind == .gradientBlend, key.hasPrefix("_rt_imagelayercomposite_") {
                    let parts = key.dropFirst("_rt_imagelayercomposite_".count).split(separator: "_", omittingEmptySubsequences: false)
                    guard parts.count == 2, ["a","b"].contains(parts[1]),
                          let id = Int(parts[0]), id >= 0, String(id) == parts[0] else { throw SceneDrawingError.invalid("effect layer ID") }
                    layerID = id
                    continue
                }
                guard index == 0 || ray, (1...(kind == .watercaustics ? 5 : 3)).contains(i), !path.lowercased().hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("effect sampler")
                }
                do {
                    let vector = i == 1 && (kind == .shake || kind == .waterflow)
                    textures[i] = try vector ? resources.vectorMap(path) : resources.image(path)
                } catch let error as SharedFieldError where ray && i == 2 && key == "util/clouds_256" {
                    missingRayNoise = error
                } catch let error as SharedFieldError where kind == .pulse && i == 1 && key == "util/noise" {
                    // Exporters often leave a noise binding on an audio-driven
                    // or zero-noise pulse. Resolve the controls before failing.
                    missingPulseNoise = error
                } catch SceneInputError.missing where kind == .shake && i == 1 &&
                        ["util/white", "util/white.tex"].contains(key) {
                    textures[i] = Texture(CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
                }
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
        if kind == .gradientBlend {
            guard passes.count == 1 else { throw SceneDrawingError.invalid("gradient pass count") }
            // The stock gradient uses source, threshold, and optional
            // opacity. Keep the threshold separate from the opacity mask.
            let overlay = textures[1]
            let matte = textures[3]
            if textures[2] == nil {
                do { textures[2] = try resources.image("util/clouds_256") }
                catch SceneInputError.missing { }
            }
            textures[3] = textures[2]
            textures[2] = overlay
            textures[1] = try bindings.scalar(combos, "OPACITYMASK", 1) != 0 ? matte : nil
        }
        if kind == .shafts {
            // The same three bindings are used by image and direct passes.
            // Preserve the gradient separately from both noise and opacity.
            let gradient = try bindings.scalar(combos, "RENDERING") == 1
            var ramp = gradient ? textures[2] : nil
            if gradient, ramp == nil {
                do { ramp = try resources.image("gradient/gradient_iridescent") }
                catch SceneInputError.missing { } // Use the authored endpoint colors.
            }
            textures[2] = textures[1]
            textures[1] = textures[3]
            textures[3] = ramp
        }
        let usesStockPhase = kind == .foliagesway && (parameters["speeduv"] != nil || parameters["speed"] == nil)
        if textures[2] == nil, missingRayNoise == nil, usesStockPhase || ray || kind == .shafts {
            // The scene can omit the built-in noise field. A supplied map
            // still takes precedence and missing shared assets stay optional.
            let candidates = kind == .shine ? ["util/clouds_256", "util/noise"]
                : [kind == .godrays ? "util/clouds_256" : "util/noise"]
            for candidate in candidates {
                do {
                    textures[2] = try resources.image(candidate)
                    break
                } catch let error as SharedFieldError where ray {
                    missingRayNoise = error
                    break
                } catch SceneInputError.missing { continue }
            }
        }
        if ray {
            let shine = kind == .shine
            // The exported five-stage effect carries both color and
            // coverage. Loose, single-pass highlights use a scalar mask.
            if passes.count == 5 {
                let kernel = try bindings.scalar(combos, "KERNEL", 0)
                rayBlurRadius = kernel == 2 || kernel == 3 ? 1 : kernel == 1 || kernel == 7 ? 3 : 6
            }
            let samples = shine ? [4, 8, 15, 30] : [30, 50]
            guard let index = try Int(exactly: bindings.scalar(combos, "SAMPLES", shine ? 1 : 0)),
                  samples.indices.contains(index),
                  let edges = try Int(exactly: bindings.scalar(combos, "EDGES", 4)), (1...16).contains(edges),
                  let blend = try Int(exactly: bindings.scalar(combos, "BLENDMODE", 9)), (0...32).contains(blend) else {
                throw SceneDrawingError.unsupported("ray quality or blending")
            }
            rayOptions = try SIMD4(Float(samples[index]), Float(shine ? edges : 1), Float(blend),
                                   bindings.scalar(combos, "NOISE", 1) == 0 ? 0 : 1)
        }
        if kind == .shimmer {
            guard passes.count <= 1 else { throw SceneDrawingError.unsupported("shimmer pass count") }
            if textures[3] == nil {
                do { textures[3] = try resources.image("gradient/gradient_ferro_fluid") }
                catch SceneInputError.missing { }
            }
        }
        if kind == .glitter {
            if try bindings.scalar(combos, "MASK", 1) == 0 { textures[1] = nil }
            if textures[2] == nil {
                do { textures[2] = try resources.image("util/perlin_256") }
                catch SceneInputError.missing { }
            }
        }
        if kind == .cloudmotion {
            guard passes.count == 1, textures[3] == nil else { throw SceneDrawingError.invalid("cloud motion layout") }
            if textures[2] == nil {
                do { textures[2] = try resources.image("util/perlin_256") }
                catch SceneInputError.missing { textures[2] = Texture(WorkshopFilter.noiseImage()) }
            }
        }
        if kind == .cloudmotion || kind == .glitter || kind == .shafts || kind == .foliagesway,
           let field = textures[2], !field.isAnimated {
            textures[2] = Texture(kind == .shafts ? field.lightingField : field.first.opaqueField())
        }
        if textures[2] == nil, (kind == .waterripple && !rippleNormalFirst) || kind == .waterflow {
            textures[2] = try resources.waterMap(ripple: kind == .waterripple)
        }
        if kind == .filmgrain || kind == .clouds || kind == .vhs {
            if textures[1] == nil {
                do { textures[1] = try resources.image(kind == .clouds ? "util/clouds_256" : "util/noise") }
                catch SceneInputError.missing {
                    if kind == .vhs { textures[1] = Texture(WorkshopFilter.noiseImage()) }
                }
            }
            // The fourth noise channel is independent data. Premultiplication
            // would bias the signal toward black before bilinear filtering.
            if let field = textures[1], !field.isAnimated {
                textures[1] = Texture(field.first.opaqueField())
            }
        }
        if kind == .watercaustics {
            let fields = try resources.causticMaps(textures)
            textures[2] = fields?.0
            textures[3] = fields?.1
        }
        if kind == .xray, textures[2] == nil {
            do { textures[2] = try resources.image("particle/halo_6") }
            catch SceneInputError.missing { } // Approximate the halo without a shared asset directory.
        }
        let reversed = rippleNormalFirst || [.filmgrain, .pulse, .xray, .blend, .clouds, .depthparallax, .depthshimmer, .vhs, .sampledGrain, .sampledTint].contains(kind)
        mask = textures[reversed ? 2 : 1]
        directionMask = textures[3]
        if kind == .shine, let mask, !mask.isAnimated, mask.texFormat == 9 {
            shineMask = ShineMask(mask.first)
        }
        func track(_ name: String, _ x: Double, _ y: Double? = nil, _ z: Double? = nil) throws -> Track {
            try bindings.track(parameters, name, Vector(x, y ?? x, z ?? x, 1), count: z != nil ? 3 : y != nil ? 2 : 1)
        }
        func flag(_ name: String, _ defaultValue: Double) throws -> Track {
            try bindings.track(combos, name, Vector(repeating: defaultValue))
        }
        let audioMode = try bindings.scalar(combos, "AUDIOPROCESSING")
        let pulseNoise = kind == .pulse ? try track("noiseamount", 0) : Track(.zero)
        if kind == .pulse {
            if audioMode > 0 || (pulseNoise.isConstant && pulseNoise.at(0).x == 0) {
                textures[1] = nil
            } else if textures[1] == nil {
                if let missingPulseNoise { throw missingPulseNoise }
                do { textures[1] = try resources.image("util/noise") }
                catch SceneInputError.missing { textures[1] = Texture(WorkshopFilter.noiseImage()) }
            }
            if let field = textures[1], !field.isAnimated {
                textures[1] = Texture(field.lightingField)
            }
        }
        map = textures[reversed ? 1 : 2]
        if audioMode > 0 {
            audio = try track("audioamount", 1)
        } else { audio = nil }
        if kind == .pulse || kind == .shake {
            frequencies = (0, 1)
            if audioMode > 0 {
                if kind == .shake, parameters["audiobounds"] == nil {
                    parameters["audiobounds"] = "0 1.2"
                }
                pulseAudio = try PulseAudio(mode: audioMode, parameters: parameters, bindings: bindings)
            }
        } else {
            frequencies = try (bindings.scalar(parameters, "frequencymin", 0).clamped(to: 0...1),
                               bindings.scalar(parameters, "frequencymax", 1).clamped(to: 0...1))
        }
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
            if projectionCorners == nil, parameters["perspective"] != nil {
                wavePerspective = try track("perspective", 0)
            }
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
            if parameters["feather"] == nil { flowStyle = SurfaceWater.flowStyle(in: resources.archive) }
            inputs = try [track("speed", 1), track("strength", 1), track("phasescale", flowStyle == .single ? 1 : 2),
                          track("feather", 0.4)]
        case .pulse:
            pulseTiming = try PulseTiming(pair: MeshProgram.pair("effects/pulse", resources: resources))
            legacyPulseOpacity = audio == nil && parameters["tinthigh"] == nil && parameters["tintlow"] == nil
                && combos["PULSEALPHA"] == nil && combos["PULSECOLOR"] == nil
            pulseBlend = Float(try bindings.scalar(combos, "BLENDMODE", 9).clamped(to: 0...32))
            inputs = try [track("speed", 3), track("amount", 1), track("bounds", 0, 1),
                          track("phase", 0), track("power", 1), track("tintlow", 1, 1, 1),
                          track("tinthigh", 1, 1, 1), flag("PULSEALPHA", 0), flag("PULSECOLOR", 1),
                          pulseNoise, track("noisespeed", pulseTiming.defaultNoiseSpeed)]
        case .scroll:
            inputs = try [track("speedx", 0), track("speedy", 0), track("repeat", 1, 1)]
        case .spin:
            inputs = try [track("speed", 1), track("phase", 0), track("size", 0.1), track("angle", 0),
                          track("center", 0.5, 0.5), track("ratio", 1), track("feather", 0.002),
                          flag("ELLIPTICAL", 1), flag("REPEAT", 1)]
            if combos["NOISE"] != nil {
                spinNoise = try (flag("NOISE", 0), track("noisespeed", 5), track("noiseamount", 1),
                                 track("friction", 1, 1))
            }
        case .fisheye:
            inputs = try [track("center", 0.5, 0.5), track("distortion", 0), track("size", 1)]
        case .fringe:
            inputs = try [track("centerfalloff", 1), track("strength", 1), track("center", 0.5, 0.5),
                          track("direction", .pi / 2), flag("MODE", 0), flag("VARIATION", 0)]
        case .shafts:
            guard let mode = Int(exactly: try bindings.scalar(combos, "RAYMODE")), (0...2).contains(mode),
                  let corner = Int(exactly: try bindings.scalar(combos, "RAYCORNER")), (0...3).contains(corner)
            else { throw SceneDrawingError.invalid("light shaft direction") }
            directLight = try bindings.scalar(combos, "DIRECTDRAW") != 0
            let linearCoverage = try directLight && mode == 0 && bindings.scalar(combos, "RENDERING") == 0
            shaftStyle = try (mode, corner, track("raysmoothness", 0.5), track("noisescale", 1), linearCoverage)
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
                          track("direction", 0), track(parameters["blurscale"] == nil ? "scale" : "blurscale", 1, 1),
                          track("color", 1, 1, 1),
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
            inputs = try [track("speed", 1), track("amount", 1), track("size", 0.5),
                          track("center", 0.5, 0.5), track("angle", 0), track("phase", 0), track("feather", 0.002),
                          track("ratio", 1), flag("ELLIPTICAL", 1), flag("INNER", 0), flag("REPEAT", 1)]
        case .iris:
            inputs = try [track("speed", 1), track("noiseamount", 0.5), track("scale", 1, 1),
                          track("phase", 0), track("rough", 0.2)]
        case .vhs:
            inputs = try [track("speed", 1), track("strength", 1), track("scale", 0.3),
                          track("distortionstrength", 1), track("chromatic", 0.3),
                          track("distortionwidth", 1), track("distortionspeed", 1), track("tracking", 0.5),
                          track("artifacts", 1), flag("INVERTARTIFACTS", 1), flag("BLENDMODE", 12)]
            tapeGrayscale = try flag("GREYSCALE", 0)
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
            inputs = try [track("speed", 1), track("strength", 2), track("scale", 10),
                          track("exponent", 0.5), flag("GREYSCALE", 1), flag("BLENDMODE", 12)]
        case .gradientBlend:
            guard map != nil || referenceID != nil else { throw SceneDrawingError.invalid("gradient overlay") }
            if try bindings.scalar(combos, "EDGEGLOW") != 0 { gradientEdge = try track("edgebrightness", 1) }
            inputs = try [track("gradientscale", 0.05), track("multiply", 1), track("alpha", 1),
                          track("blendangle", 0), track("blendoffset", 0, 0), track("blendscale", 1, 1),
                          track("edgecolor", 1, 0.75, 0), flag("BLENDMODE", 0), flag("WRITEALPHA", 0),
                          flag("TRANSFORMUV", 0), flag("TRANSFORMREPEAT", 0)]
        case .xray:
            guard map != nil || referenceID != nil else { throw SceneDrawingError.invalid("x-ray overlay") }
            inputs = try [track("size", 0.2), track("multiply", 1), flag("BLENDMODE", 0)]
        case .blend:
            guard map != nil || referenceID != nil else { throw SceneDrawingError.invalid("overlay input") }
            inputs = try [track("size", 0.2), track("multiply", 1), track("alpha", 1),
                          track("blendangle", 0), track("blendoffset", 0, 0), track("blendscale", 1, 1),
                          track("ui_editor_particle_element_exponent", 2), flag("BLENDMODE", neutralWhite ? -1 : 0),
                          flag("WRITEALPHA", 0),
                          flag("TRANSFORMUV", 0), flag("TRANSFORMREPEAT", 0)]
        case .watercaustics:
            causticStyle = try (flag("MODE", 0), flag("BLENDMODE", 32))
            inputs = try [track("speed", 1), track("brightness", 1), track("granularity", 2),
                          track("colorstart", 0.7, 0.9, 1), track("glow", 0.5), track("colorend", 0.4, 0.6, 1),
                          track("distortion", 1), track("chromaticaberration", 1), track("timeoffset", 0),
                          track("alpha", 1), track("blur", 0)]
        case .depthshimmer:
            inputs = try [track("speed", 0.3), track("brightness", 1), track("color", 1, 1, 1),
                          track("granularity", 1), track("width", 0.1), track("delay", 0),
                          track("depthstart", 1), track("depthend", 0), track("fadesides", 0),
                          track("fadetop", 0), track("fadebottom", 0)]
        case .glitter:
            inputs = try [track("speed", 1), track("density", 0.5), track("scale", 1),
                          track("alpha", 1), track("color", 1, 1, 1), flag("BLENDMODE", 32)]
        case .wateroverlay:
            inputs = try [track("animationspeed", 0.5), track("strength", 0.3), track("scale", 0.666)]
        case .cloudmotion:
            inputs = try [track("speed", 0.02), track("amount", 0.1), track("granularity", 2),
                          track("direction", .pi / 2), track("granularityhorizontal", 0.5)]
        case .clouds, .fire:
            if kind == .clouds { writeCloudAlpha = try flag("WRITEALPHA", 0) }
            let start = kind == .clouds ? 1.0 : 0.25
            let speed = try kind == .clouds ? track("speed", 0.01, -0.02) : track("speed", 0.2, 0.1)
            let scale = try kind == .clouds
                ? bindings.track(parameters, "scale", Vector(1.3, 1.3, 0.5, 0.5), count: 4)
                : track("scale", 1, 1)
            inputs = try [speed, track("alpha", 1), scale,
                          track("colorstart", start, start, start),
                          track("colorend", 1, 1, 1), track("threshold", kind == .clouds ? 0 : 0.5),
                          track("smoothness", kind == .clouds ? 0 : 0.2), track("distortion", 0.1),
                          track("feather", kind == .clouds ? 0.5 : 0.2), flag("BLENDMODE", 0),
                          flag("SHADING", 1)]
        case .shimmer:
            inputs = try [track("speed", 1), track(parameters["brightness"] == nil ? "amount" : "brightness", 1),
                          track("color", 1, 1, 1), track("direction", .pi / 2), track("delay", 2),
                          track("granularity", 1), track("offset", 0), track("timescale", 0.05),
                          track("width", 1), flag("MODE", 0), flag("BLENDMODE", 32)]
        case .reflection:
            inputs = try [track("direction", 0), track("alpha", 1), track("offset", 0), flag("BLENDMODE", 9)]
        case .colorkey:
            if parameters["alpha"] == nil {
                parameters["alpha"] = parameters["write alpha"] ?? parameters["writealpha"]
            }
            inputs = try [track("tolerance", 0.1), track("alpha", 0), track("color", 1, 1, 1),
                          track("fuzziness", 0), flag("INVERT", 0), flag("FLATTEN", 0)]
        case .depthparallax:
            inputs = try [track("sens", 1), track("scale", 1, 1), track("center", 0.3), flag("QUALITY", 1),
                          track("zoom", 1)]
        case .perspective:
            inputs = try [track("point0", 0, 0), track("point1", 1, 0), track("point2", 1, 1), track("point3", 0, 1)]
        }
        if let missingRayNoise, textures[2] == nil, let rayOptions {
            // Both ray kernels multiply by intensity and sample only with
            // positive noise. A dynamic track may need the field later.
            let intensity = inputs[1], amount = inputs[7]
            let dark = intensity.isConstant && intensity.at(0).x == 0
            let clean = amount.isConstant && amount.at(0).x == 0
            if rayOptions.w != 0 && !dark && !clean { throw missingRayNoise }
        }
        renderer = try resources.surfaceRenderer()
    }

    func samplesSource(at scale: CGFloat) -> Bool {
        switch operation {
        // A normal-driven ripple reads the displaced position on the
        // original artwork. Reducing it first erases subpixel detail.
        // Keep the filtered fallback for synthetic waves at small sizes.
        case .waterripple: map != nil || scale > 0.5
        // The three tape heads displace channels independently. Sample
        // those positions before reducing the artwork to the output grid.
        case .vhs: true
        case .wateroverlay, .cloudmotion, .shake, .waterwaves, .foliagesway, .depthparallax, .twirl, .iris, .scroll: true
        default: false
        }
    }

    var canAlignWarp: Bool {
        switch operation {
        case .shake, .waterwaves, .foliagesway, .depthparallax, .twirl, .iris: canFuse
        default: false
        }
    }

    var canFuse: Bool {
        // A displaced coverage matte blends two colors, not two coordinates.
        if operation == .shake && directionMask != nil { return false }
        if operation == .twirl && mask != nil { return false }
        if operation == .waterripple, !inputs[6].isConstant || inputs[6].at(0).x != 0 { return false }
        return switch operation {
        case .wateroverlay, .cloudmotion, .shake, .waterwaves, .foliagesway, .waterripple, .pulse, .paint,
             .twirl, .iris, .colorkey, .depthparallax, .filmgrain: true
        case .scroll: mask == nil
        default: false
        }
    }

    // Multi-sample operations must still start their own chain. A later
    // warp can move the lookup coordinates of all their input samples.
    var startsChain: Bool {
        canFuse || operation == .vhs || operation == .waterflow || operation == .perspective ||
            operation == .reflection || operation == .shake
    }

    var isShake: Bool { operation == .shake }
    var isXRay: Bool { operation == .xray }
    var isWaterCaustics: Bool { operation == .watercaustics }
    var isStockShine: Bool { operation == .shine && rayBlurRadius > 0 }
    var isStockRay: Bool { (operation == .shine || operation == .godrays) && rayBlurRadius > 0 }
    var isPaintedWave: Bool { operation == .waterwaves && mask != nil }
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

    /// Every water-flow phase lies in [-0.5, 0.5]. The encoded vector
    /// ranges from -0.996 to 1.004, multiplied by 0.1 times the strength.
    /// A preceding shake only needs to supply that neighborhood.
    func flowInputRegion(_ visible: CGRect, time: Double) -> CGRect? {
        guard operation == .waterflow, audio == nil, mask?.normalizedArtwork == true, mask?.texFormat != 8 else { return nil }
        let margin = abs(inputs[1].at(time).x) * 0.051
        guard margin.isFinite, margin < 0.5 else { return nil }
        return visible.insetBy(dx: -margin, dy: -margin)
    }

    func planeProjection(at time: Double) -> [SIMD4<Float>]? {
        guard operation == .perspective, mask == nil, referenceID == nil else { return nil }
        var controls = [SIMD4<Float>](repeating: .zero, count: 6)
        SurfaceMotion.project(inputs.map { $0.at(time) }, into: &controls)
        guard controls[5].y != 0 else { return nil }
        return Array(controls[1...3])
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
               waterProjection: CGSize? = nil, previousLayers: [Int: CIImage], following: [SurfaceEffect] = [],
               grid: WarpGrid? = nil, target: CGRect? = nil,
               pointScroll: Bool = false, artwork: CIImage? = nil, filtered: Bool = false,
               sourceTint: Vector = .white, normalized: Bool = false, artworkSize: CGSize? = nil,
               visiblePlane: CGRect? = nil) throws -> CIImage {
        guard following.count < 8, following.isEmpty || (startsChain && following.allSatisfy(\.canFuse)) else {
            throw SceneDrawingError.invalid("surface chain")
        }
        // A unit quadrilateral before a displacement leaves the sampling
        // position unchanged. Use the single warp kernel instead of the
        // general multi-stage fragment evaluator for this common export.
        if following.count == 1, following[0].operation == .waterripple,
           let rows = planeProjection(at: time),
           rows[0].y == 1, rows[0].z == 0, rows[0].w == 0,
           rows[1].y == 0, rows[1].z == 1, rows[1].w == 0,
           rows[2].y == 0, rows[2].z == 0, rows[2].w == 1,
           input.extent == (target ?? input.extent), grid == nil {
            return try following[0].apply(to: input, time: time, spectrum: spectrum, pointer: pointer,
                                          parallaxPointer: parallaxPointer, waterProjection: waterProjection,
                                          previousLayers: previousLayers, target: target, artwork: artwork,
                                          filtered: filtered, sourceTint: sourceTint, normalized: normalized,
                                          artworkSize: artworkSize)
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
            if stage.operation == .shafts {
                let start = values.count - 12
                var points = values[(start + 3)...(start + 6)].map { Vector($0) }
                let size = artworkSize ?? input.extent.size
                if stage.directLight, size.width > 0, size.height > 0 {
                    // Direct quads use normalized coordinates in a square
                    // centered on the authored layer, measured in heights.
                    for i in points.indices {
                        points[i].x = 0.5 + (points[i].x - 0.5) * size.height / size.width
                    }
                }
                var projection = [SIMD4<Float>](repeating: .zero, count: 6)
                SurfaceMotion.project(points, into: &projection)
                for i in 1...3 {
                    values[start + 2 + i] = projection[5].y == 0 ? .zero : projection[i]
                }
            }
            if stage.operation == .waterwaves || stage.operation == .waterripple {
                // The direction is scalar. Its spare lanes map a framebuffer
                // UV delta into the full, uncropped project plane.
                let lane = values.count - 12 + 4
                values[lane].y = 0
                values[lane].z = 0
                if let projected = waterProjection, projected.width >= 1, projected.height >= 1,
                   projected != input.extent.size {
                    values[lane].y = Float(input.extent.width / projected.width)
                    values[lane].z = Float(input.extent.height / projected.height)
                }
            }
        }
        if pointScroll && operation == .scroll { values[3].z = 1 }
        if operation == .blend || operation == .gradientBlend {
            // Offsets and rotation use authored pixels even when the effect
            // runs on a reduced-resolution intermediate.
            let size = artworkSize ?? input.extent.size
            values[10].z = Float(size.width)
            values[10].w = Float(size.height)
            if operation == .blend {
                let overlay = map?.first.extent.size ?? size
                values[11].y = Float(overlay.width)
                values[11].z = Float(overlay.height)
            }
        }
        return try renderer.apply(images, uniforms: values, grid: grid, target: target, immutableMaps: immutableMaps,
                                  normalizedMaps: normalizedMaps, artwork: artwork, filtered: filtered,
                                  sourceTint: sourceTint, normalized: normalized, visiblePlane: visiblePlane,
                                  shineMask: shineMask)
    }

    private func encode(time: Double, spectrum: [Float], pointer: CGPoint, previousLayers: [Int: CIImage],
                        images: inout [CIImage?], values: inout [SIMD4<Float>]) throws {
        let secondary: CIImage?
        if let referenceID {
            guard let image = previousLayers[referenceID] else { throw SceneDrawingError.invalid("unavailable effect layer") }
            secondary = image
        } else if operation == .cloudmotion || operation == .glitter || operation == .filmgrain || operation == .vhs || operation == .foliagesway ||
                  operation == .clouds || operation == .pulse || operation == .shafts,
                  let map, map.isAnimated {
            secondary = map.frame(at: time).opaqueField()
        } else { secondary = map?.frame(at: time) }
        var modulation: Float = 1
        if let pulseAudio, let audio {
            modulation = Float(pulseAudio.level(at: time, spectrum: spectrum) * audio.at(time).x.clamped(to: 0...16))
        } else if let audio, spectrum.count == 128 {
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
        if operation == .shimmer { SurfaceShimmer.prepare(&uniforms, time: time) }
        if let tapeGrayscale {
            // The tracking head moves once per field. Reduce oscillators in
            // double precision so the scan stays smooth during long sessions.
            let t = time * Double(uniforms[1].x).clamped(to: -128...128)
            let split = Double(uniforms[5].x).clamped(to: 0...0.1)
            func wobble(_ rate: Double, _ amplitude: Double) -> Double {
                let p = 0.5 + 0.25 * sin(t * rate)
                return split * amplitude * p * p * (3 - 2 * p)
            }
            let green = wobble(22, 0.0019)
            uniforms[4].y = Float(0.005 * split + green)
            uniforms[4].z = Float(-0.004 * split - green)
            uniforms[5].y = Float(wobble(14, 0.0021) - wobble(26, 0.0017) - 0.0065 * split)
            uniforms[5].z = Float(0.0045 * split)
            let scan = t * Double(uniforms[7].x)
            uniforms[6].y = Float(scan - floor(scan))
            let pulse = max(0, sin(t))
            uniforms[6].z = Float(0.02 * pulse * pulse * pulse * pulse) * uniforms[4].x
            uniforms[1].y = Float(t - floor(t))
            uniforms[11].y = Float(tapeGrayscale.at(time).x)
        }
        if operation == .shake, pulseAudio != nil {
            // Audio replaces the oscillator. Applying it to strength would
            // square the signal and leave the artwork moving during silence.
            uniforms[7] = SIMD4(1, modulation, 0, 0)
            uniforms[0].z = 1
        }
        if operation == .waterwaves {
            uniforms[5].z = Float(wavePerspective?.at(time).x.clamped(to: 0...0.2) ?? 0)
        }
        if let rayOptions {
            uniforms[8].y = rayOptions.w
            uniforms[10].z = rayOptions.x
            uniforms[10].w = rayOptions.y
            uniforms[11].z = rayOptions.z
            uniforms[11].w = rayBlurRadius
            if rayOptions.w == 0 { uniforms[8].x = 0 }
        }
        if operation == .pulse {
            if !legacyPulseOpacity, pulseAudio == nil {
                uniforms[4].x += pulseTiming.phaseOffset
                let velocity = pulseTiming.noiseVelocity(speed: uniforms[11].x)
                uniforms[11].x = velocity.x
                uniforms[11].y = velocity.y
            }
            uniforms[9].y = pulseBlend
            uniforms[9].z = legacyPulseOpacity ? 1 : 0
            uniforms[9].w = pulseAudio == nil ? 0 : 1
        }
        if operation == .spin {
            // Speed is radians per second. Phase is a fraction of a turn.
            // Angle orients the ellipse and must leave stationary artwork in place.
            var theta = time * inputs[0].at(time).x + inputs[1].at(time).x * 2 * .pi
            if let noise = spinNoise, noise.enabled.at(time).x != 0 {
                let tick = time * noise.speed.at(time).x
                let friction = noise.friction.at(time)
                let power = (cos(tick) < 0 ? friction.x : friction.y).clamped(to: 0.01...10)
                let wave = (1 + sin(tick)) * 0.5
                let eased = cos(tick) < 0 ? 1 - pow(1 - wave, power) : pow(wave, power)
                theta += noise.amount.at(time).x * (2 * eased - 1 + 0.16 * sin(tick * 0.17))
            }
            let orientation = uniforms[8].x == 0 ? 0 : inputs[3].at(time).x
            uniforms[1] = SIMD4(Float(cos(theta)), Float(sin(theta)), Float(cos(orientation)), Float(sin(orientation)))
            uniforms[5].y = 1 - uniforms[5].y
        }
        if operation == .waterflow { SurfaceWater.flow(into: &uniforms, style: flowStyle) }
        if operation == .wateroverlay { WaterOverlay.prepare(&uniforms, time: time) }
        if let shimmerBlend { DepthShimmer.prepare(&uniforms, time: time, blend: shimmerBlend) }
        if operation == .gradientBlend {
            uniforms[1].y = Float(gradientEdge?.at(time).x.clamped(to: 0...5) ?? 0)
        }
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
            // 0 illuminates an image, 1 emits directly, 2 is the default
            // linear quad whose colored light is weighted by beam coverage.
            uniforms[11].w = shaftStyle.linearCoverage ? 2 : (directLight ? 1 : 0)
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
        if operation == .twirl {
            // The phase is specified in turns. Angle orients the ellipse
            // independently of the oscillation around its center.
            let axis = uniforms[9].x == 0 ? 0 : inputs[4].at(time).x
            let phase = time.truncatingRemainder(dividingBy: 432000) * inputs[0].at(time).x
                      + inputs[5].at(time).x * 2 * .pi
            uniforms[5] = SIMD4(Float(cos(axis)), Float(sin(axis)), Float(sin(phase)), 0)
            if uniforms[9].x == 0 { uniforms[8].x = 1 }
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
                // The beat moves both axes together, with a different
                // phase on each axis. The opening gaze is off-center.
                let phase = beat * 2.5
                return SIMD2(sin(phase + 1), sin(phase + 2)) + sin(beat * 1.9)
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
    private let library: MTLLibrary
    private var specialized: [Float: MTLComputePipelineState] = [:]

    // Hot single-pass filters share the general implementation. A fixed
    // mode lets Metal eliminate the other filters and their register use.
    private func singlePass(_ mode: Float) -> MTLComputePipelineState {
        if let cached = specialized[mode] { return cached }
        switch mode {
        case Self.blurMode, Float(SurfaceEffect.Kind.waterflow.rawValue), Float(SurfaceEffect.Kind.scroll.rawValue),
             Float(SurfaceEffect.Kind.perspective.rawValue), Self.refractionMode: break
        default: return pipeline
        }
        let constants = MTLFunctionConstantValues()
        var code = Int32(mode)
        constants.setConstantValue(&code, type: .int, index: 0)
        let function = try? library.makeFunction(name: "surface", constantValues: constants)
        let state = function.flatMap { try? device.makeComputePipelineState(function: $0) } ?? pipeline
        specialized[mode] = state
        return state
    }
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
    private var lastUse: [SourceKey: UInt64] = [:]

    // Animated cameras can fill the entire pool with obsolete sizes of
    // the same image in the first few frames. Protect all variants in use
    // this frame or the previous one, including shared layer inputs.
    private func makeSourceRoom(_ bytes: Int) {
        guard stream.hasOrderedConsumer,
              cachedSourceBytes + bytes > 64 * 1024 * 1024 || sourcesByImage.count >= 128 else { return }
        for (key, frame) in lastUse where stream.frameNumber &- frame > 1 {
            if let old = sourcesByImage.removeValue(forKey: key) { cachedSourceBytes -= old.1.allocatedSize }
            lastUse[key] = nil
        }
    }

    private static func mipPixels(width: Int, height: Int) -> Int {
        var w = width, h = height, count = w * h
        while w > 1 || h > 1 {
            w = max(1, w / 2)
            h = max(1, h / 2)
            count += w * h
        }
        return count
    }

    private struct MapKey: Hashable {
        let image: ObjectIdentifier
        let limit: Int
        let scalar: Bool
        let mipmapped: Bool
    }
    // Retain the owner to prevent an identifier from being reused for an
    // unrelated image. No canvas, video, atlas or layer outputs enter here.
    private var uploads: [MapKey: (CIImage, MTLTexture)] = [:]
    private(set) var cachedMapBytes = 0
    private var lastOutput: (image: CIImage, texture: MTLTexture, uv: SIMD4<Float>?)?

    func stripUV(for image: CIImage) -> SIMD4<Float>? {
        lastOutput?.image === image ? lastOutput?.uv : nil
    }

    func reuse(_ image: CIImage, _ texture: MTLTexture) {
        if stream.active { lastOutput = (image, texture, nil) }
    }

    private func checkUploads() {
        if uploadGeneration != stream.generation {
            sourcesByImage.removeAll()
            lastUse.removeAll()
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
        if let cached = sourcesByImage[key] {
            lastUse[key] = stream.frameNumber
            return cached.1
        }
        makeSourceRoom(key.width * key.height * 4)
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
        lastUse[key] = stream.frameNumber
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
        self.library = library
        canvas = supportsFetch ? try SceneCanvas(device: card, library: library) : nil
        let function = try library.makeFunction(name: "surface", constantValues: MTLFunctionConstantValues())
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
        lastOutput = (result, texture, nil)
        if asCanvas && bounds == rect { stream.registerCanvas(result, texture: texture) }
        return bounds == rect ? result : result.cropped(to: bounds)
    }

    // Share a fixed full-resolution allowance between all motion trails.
    // Each can retain its current and previous RGBA8 sample. Rasterizing
    // here releases the rest of the previous frame's lazy image graph.
    private var availableHistoryPixels = 12_582_912

    func historyImage(_ input: CIImage, reservation: inout Int) throws -> CIImage {
        let rect = input.extent
        if rect.origin == .zero, rect == rect.integral, (1...8192).contains(rect.width),
           (1...8192).contains(rect.height), rect.width * rect.height <= 12_582_912 {
            let count = Int(rect.width * rect.height)
            if count <= availableHistoryPixels + reservation {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba8Unorm, width: Int(rect.width), height: Int(rect.height), mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
                if let texture = device.makeTexture(descriptor: descriptor),
                   let result = CIImage(mtlTexture: texture, options: [.colorSpace: space]),
                   let commands = stream.commandBuffer() {
                    context.render(input, to: texture, commandBuffer: commands, bounds: rect, colorSpace: space)
                    try stream.submit(commands, pixels: count)
                    availableHistoryPixels += reservation - count
                    reservation = count
                    return result
                }
            }
        }
        // The compact fallback keeps the existing two 512² image bound.
        availableHistoryPixels += reservation
        reservation = 0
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

    // Fused warps can each carry several coverage and direction maps.
    // Preserve their usual resolution whenever the entire chain fits.
    // Otherwise reserve the artwork and destination first, then share
    // the remaining pixels among the maps without changing their UVs.
    static func mapEdgeLimit(_ images: ArraySlice<CIImage?>, destination: CGRect, storage: CGRect) -> CGFloat {
        let limit = min(4096, 2 * max(destination.width, destination.height))
        guard images.count > 3, limit > 1 else { return limit }
        let available = 50_331_648 - storage.width * storage.height - destination.width * destination.height
        guard available > 0, available < CGFloat(images.count) * (limit + 2) * (limit + 2) else { return limit }
        func fits(_ edge: CGFloat) -> Bool {
            var remaining = available
            for case let map? in images {
                let rect = map.extent
                let scale = min(1, edge / max(rect.width, rect.height))
                let size = rect.applying(.init(scaleX: scale, y: scale)).integral
                remaining -= size.width * size.height
                if remaining < 0 { return false }
            }
            return true
        }
        guard !fits(limit) else { return limit }
        // Up to twelve steps. The allocation checks remain authoritative
        // for every texture, including cached uploads and mip chains.
        var low = 1, high = Int(limit)
        while high - low > 1 {
            let middle = (low + high) / 2
            if fits(CGFloat(middle)) { low = middle } else { high = middle }
        }
        return CGFloat(low)
    }

    func apply(_ images: [CIImage?], uniforms: [SIMD4<Float>], grid: WarpGrid? = nil, target: CGRect? = nil,
               immutableMaps: UInt32 = 0, normalizedMaps: UInt32 = 0, artwork: CIImage? = nil, filtered: Bool = false,
               sourceTint: Vector = .white, normalized: Bool = false, visiblePlane: CGRect? = nil,
               shineMask: ShineMask? = nil) throws -> CIImage {
        checkUploads()
        guard let image = images.first ?? nil, let commands = stream.commandBuffer() else {
            throw SceneDrawingError.invalid("surface input")
        }
        var length = UInt32(uniforms.count / 12)
        guard (1...8).contains(length), uniforms.count == Int(length) * 12,
              images.count == 1 + 3 * Int(length) else { throw SceneDrawingError.invalid("surface inputs") }
        var pixels = 0, allocated = 0, reused = 0
        func buffer(_ rect: CGRect, format: MTLPixelFormat = .rgba16Float, transient: Bool = false,
                    mipmapped: Bool = false) throws -> MTLTexture {
            guard (1...16_384).contains(rect.width), (1...16_384).contains(rect.height),
                  rect.width * rect.height <= 16_777_216 else { throw SceneDrawingError.budget("surface dimensions") }
            var cost = Int(rect.width * rect.height)
            if mipmapped { cost = Self.mipPixels(width: Int(rect.width), height: Int(rect.height)) }
            pixels += cost
            allocated += cost
            guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(rect.width),
                                                                     height: Int(rect.height), mipmapped: mipmapped)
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
                 Float(SurfaceEffect.Kind.iris.rawValue), Float(SurfaceEffect.Kind.cloudmotion.rawValue),
                 Float(SurfaceEffect.Kind.wateroverlay.rawValue), Float(SurfaceEffect.Kind.twirl.rawValue),
                 Float(SurfaceEffect.Kind.depthparallax.rawValue): return true
            default: return false
            }
        }
        // A pure UV warp cannot extend the range of its input. Restrict
        // byte storage to verified normalized art and non-amplifying tints.
        let bounded = normalized && artwork != nil && max(sourceTint.x, sourceTint.y, sourceTint.z) <= 1
        // Wide orthographic planes only need a horizontal strip. Include
        // four texels on either side for filtering and round outward. Keep
        // its width fixed as the pointer moves so the scratch texture fits.
        var storage = destination
        let flow = uniforms[0].x == Float(SurfaceEffect.Kind.waterflow.rawValue)
        let shake = motionOnly && uniforms[0].x == Float(SurfaceEffect.Kind.shake.rawValue)
        let windowed = grid == nil && ((length == 1 && flow) || shake)
        if windowed, let visiblePlane, destination.origin == .zero, destination == destination.integral,
           destination.width <= 16_384, destination.width * destination.height <= 16_777_216,
           visiblePlane.width > 0, visiblePlane.width < 0.8, visiblePlane.maxX > 0, visiblePlane.minX < 1 {
            let width = min(destination.width, ceil(visiblePlane.width * destination.width) + 9)
            let left = floor(visiblePlane.minX * destination.width) - 4
            storage.origin.x = min(destination.width - width, max(0, left))
            storage.size.width = width
        }
        let output = try buffer(storage, format: motionOnly && !paintFirst && bounded ? .rgba8Unorm : .rgba16Float,
                                transient: true)
        var staged: [MapKey: (CIImage, MTLTexture)] = [:]
        var stagedBytes = 0
        let limit = Self.mapEdgeLimit(images.dropFirst(), destination: destination, storage: storage)
        let maps: [MTLTexture?] = try images.dropFirst().enumerated().map { slot, original in
            guard let original else { return nil }
            if slot == 2, uniforms[0].x == Self.refractionMode, let backdrop = stream.texture(for: original) {
                pixels += backdrop.width * backdrop.height
                guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
                return backdrop
            }
            var item = original
            // UV samplers do not need a full 8K allocation for a small
            // viewport. Keep up to twice the target's linear resolution.
            let factor = limit / max(item.extent.width, item.extent.height)
            if factor < 1 { item = item.transformed(by: .init(scaleX: factor, y: factor)) }
            let size = item.extent.integral
            let cacheable = immutableMaps & (1 << slot) != 0
            // Ordinary masks only supply red-channel coverage. Shake and
            // water flow carry an extra vector component (sometimes alpha).
            let operation = uniforms[(slot / 3) * 12].x
            let scalar = slot % 3 == 0 && operation != Self.nitroMode && operation != Self.refractionMode
                && operation != Float(SurfaceEffect.Kind.shake.rawValue)
                && operation != Float(SurfaceEffect.Kind.waterflow.rawValue)
            let smooth = (operation == Float(SurfaceEffect.Kind.clouds.rawValue) || operation == Self.nitroMode)
                && uniforms[(slot / 3) * 12 + 7].x > 0
            let lod = slot % 3 == 1 && (smooth || operation == Float(SurfaceEffect.Kind.vhs.rawValue))
                && max(size.width, size.height) > 1
            let key = MapKey(image: ObjectIdentifier(original), limit: factor < 1 ? Int(limit) : 0,
                             scalar: scalar, mipmapped: lod)
            if cacheable, let cached = uploads[key] ?? staged[key] {
                pixels += lod ? Self.mipPixels(width: cached.1.width, height: cached.1.height)
                              : cached.1.width * cached.1.height
                guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
                return cached.1
            }
            // Decoded 8-bit maps need no half-float expansion. Retain
            // precision for filtered, wide-gamut and generated inputs.
            let knownByteMap = normalizedMaps & (1 << slot) != 0
            let raw = factor >= 1 && cacheable && (knownByteMap ||
                (original.cgImage?.bitsPerComponent == 8 && original.cgImage?.colorSpace?.name == CGColorSpace.sRGB))
            let format: MTLPixelFormat = scalar ? (raw ? .r8Unorm : .r16Float) : (raw ? .rgba8Unorm : .rgba16Float)
            let source = try buffer(size, format: format, transient: !cacheable && !lod, mipmapped: lod)
            context.render(item, to: source, commandBuffer: commands, bounds: size, colorSpace: space)
            if lod {
                guard let blit = commands.makeBlitCommandEncoder() else { throw SceneDrawingError.invalid("effect mipmaps") }
                blit.generateMipmaps(for: source)
                blit.endEncoding()
            }
            if cacheable, uploads.count + staged.count < 128,
               cachedMapBytes + stagedBytes + source.allocatedSize <= 64 * 1024 * 1024 {
                staged[key] = (original, source)
                stagedBytes += source.allocatedSize
            }
            return source
        }
        let source: MTLTexture
        var sourceUV: SIMD4<Float>?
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
        } else if target == nil, let previous = lastOutput, previous.image === image,
                  previous.uv == nil || (windowed && flow) {
            // Adjacent kernels on our own queue can sample the exact half-float
            // output. A crop, tint or other CI operation breaks object identity.
            source = previous.texture
            sourceUV = previous.uv
            pixels += source.width * source.height
            guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("effect textures") }
        } else if let key, let cached = sourcesByImage[key] {
            lastUse[key] = stream.frameNumber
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
        var intermediates: [MTLTexture] = []
        let godRays = uniforms[0].x == Float(SurfaceEffect.Kind.godrays.rawValue)
        if length == 1, godRays || uniforms[0].x == Float(SurfaceEffect.Kind.shine.rawValue) {
            // Two half-size targets alternate between the highlight extraction,
            // ray integration and separable blur. Stock rays retain RGB
            // and coverage even at the reduced resolution.
            let half = CGRect(x: 0, y: 0, width: (output.width + 1) / 2, height: (output.height + 1) / 2)
            let format: MTLPixelFormat = godRays || uniforms[11].w != 0 ? .rgba8Unorm : .r16Float
            let a = try buffer(half, format: format, transient: true)
            let b = try buffer(half, format: format, transient: true)
            let active = shineMask?.coverage(uniforms, size: half.size) ?? ShineMask.full
            for (index, pair) in [(sources[0], a), (a, b), (b, a), (a, b)].enumerated() {
                guard let pass = commands.makeComputeCommandEncoder() else { throw SceneDrawingError.invalid("shine pass") }
                pass.setComputePipelineState(shine)
                var stage = UInt32(index)
                uniforms.withUnsafeBytes { pass.setBytes($0.baseAddress!, length: $0.count, index: 0) }
                pass.setBytes(&stage, length: MemoryLayout<UInt32>.stride, index: 1)
                active.withUnsafeBytes { pass.setBytes($0.baseAddress!, length: $0.count, index: 2) }
                pass.setTexture(pair.0, index: 0)
                pass.setTexture(sources[1], index: 1)
                pass.setTexture(sources[2], index: 2)
                pass.setTexture(pair.1, index: 3)
                pass.dispatchThreads(MTLSize(width: a.width, height: a.height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                pass.endEncoding()
            }
            sources[3] = b
            intermediates = [a, b]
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
            intermediates = [a, b]
        }
        let blur = uniforms[0].x == Self.blurMode && length == 1
        if blur, uniforms[11].w == 0 {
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
            intermediates = [scratch]
        }
        guard let encoder = commands.makeComputeCommandEncoder() else { throw SceneDrawingError.invalid("surface encoder") }
        let state = length > 1 ? (motionOnly ? motion : chain) : (motionOnly ? singleMotion : singlePass(uniforms[0].x))
        encoder.setComputePipelineState(state)
        if motionOnly {
            var coordinates = grid?.coordinates ?? SIMD4<Float>(1, 1, 0, 0)
            encoder.setBytes(&coordinates, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        }
        var parameters = uniforms
        if storage != destination || sourceUV != nil {
            // Evaluate the effect in the full plane's coordinate system.
            // Remap only the reads from a preceding cropped shake pass.
            parameters[11] = SIMD4(Float(storage.minX), Float(destination.width), sourceUV?.x ?? 1, sourceUV?.z ?? 0)
        }
        parameters.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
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
        for texture in intermediates { stream.recycleIntermediate(texture) }
        for (key, value) in staged { uploads[key] = value }
        cachedMapBytes += stagedBytes
        guard let result = CIImage(mtlTexture: output, options: [.colorSpace: space]) else {
            throw SceneDrawingError.invalid("surface output")
        }
        if let key, sourcesByImage[key] == nil { makeSourceRoom(source.allocatedSize) }
        if let key, let artwork, sourcesByImage[key] == nil, sourcesByImage.count < 128,
           cachedSourceBytes + source.allocatedSize <= 64 * 1024 * 1024 {
            sourcesByImage[key] = (artwork, source)
            lastUse[key] = stream.frameNumber
            cachedSourceBytes += source.allocatedSize
        }
        if storage != destination {
            // Keep the full logical extent for CI consumers, including a
            // compact mesh upload that cannot use the direct UV transform.
            let placed = result.transformed(by: CGAffineTransform(translationX: storage.minX, y: 0))
                .composited(over: CIImage.clear.cropped(to: destination))
            if stream.active {
                let uv = SIMD4(Float(destination.width / storage.width), 1, Float(-storage.minX / storage.width), 0)
                lastOutput = (placed, output, uv)
            }
            return placed
        }
        if blur, uniforms[11].z > 0 { stream.registerCanvas(result, texture: output) }
        if stream.active { lastOutput = (result, output, nil) }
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

    \(blendLibrary)

    // Both film grain and tape noise use two overlapping fields. Keep the
    // repeats isotropic and anchor both at the top left of the image.
    float4 filmCoordinates(float2 uv, float2 extent, float scale, float phase) {
        float2 density = float2(extent.x / extent.y, 1) * clamp(scale, 0.001f, 1024.0f);
        float2 drift = phase * float2(1, -1);
        float2 local = uv - float2(0, 1);
        return float4((local + drift) * density, (local - 2.5f * drift) * (0.52f * density));
    }

    // Tape heads filter straight color independently of coverage. Dividing
    // after filtering would turn a fractionally covered edge fully bright.
    float4 tapeHead(texture2d<float> source, float2 uv) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 sample = source.sample(edge, uv);
        if (sample.a <= 0 || sample.a >= 1) return sample;
        constexpr sampler point(coord::pixel, address::clamp_to_edge, filter::nearest);
        float2 p = uv * float2(source.get_width(), source.get_height()) - 0.5;
        float2 origin = floor(p) + 0.5;
        float4 a = source.sample(point, origin);
        float4 b = source.sample(point, origin + float2(1, 0));
        float4 c = source.sample(point, origin + float2(0, 1));
        float4 d = source.sample(point, origin + 1);
        float3 top = mix(a.rgb / max(a.a, 1e-6f), b.rgb / max(b.a, 1e-6f), fract(p.x));
        float3 bottom = mix(c.rgb / max(c.a, 1e-6f), d.rgb / max(d.a, 1e-6f), fract(p.x));
        return float4(mix(top, bottom, fract(p.y)), sample.a);
    }

    float4 tapeSample(texture2d<float> source, texture2d<float> noiseMap,
                      float2 uv, float2 extent, constant float4 *u, float mask) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
        float strength = clamp(u[2].x * u[0].z, 0.0f, 4.0f);
        if (strength == 0 || mask == 0) return source.sample(edge, uv);
        float4 coords = filmCoordinates(uv, extent, u[3].x, u[1].y);
        // Two differently stretched noise tiles produce horizontal dropout
        // streaks. A third, row-only lookup shifts the whole scan line.
        // The two tape fields are compressed by different amounts vertically.
        // Select the noise mip before applying the dropout threshold.
        float2 footprint = float2(noiseMap.get_width(), noiseMap.get_height())
            * (clamp(u[3].x, 0.001f, 1024.0f) / extent.y);
        float scanLOD = log2(max(footprint.x * 0.1f, footprint.y * 10));
        float coarseLOD = log2(max(footprint.x * 0.01f, footprint.y * 2) * 0.52f);
        float grainLOD = log2(max(footprint.x, footprint.y));
        float2 coarse = coords.zw * float2(0.01f, 2);
        float2 a = noiseMap.sample(tile, coords.xy * float2(0.1f, 10), level(scanLOD)).rg;
        float2 b = noiseMap.sample(tile, coarse, level(coarseLOD)).rg;
        float line = noiseMap.sample(tile, float2(u[1].y, coarse.y), level(coarseLOD)).r;
        float tracking = line >= 0.9f ? u[8].x * 0.005f : 0;
        float distance = abs(1 - uv.y - u[6].y);
        float band = u[6].x > 0 ? 1 - smoothstep(0.0f, 0.01f * u[6].x, distance) : 0;
        float displacement = tracking + band * strength * u[6].z;
        float chroma = clamp(u[5].x, 0.0f, 4.0f);
        float separation = 0.1f * strength * pow(chroma, 1.2f) * (a.x * a.y * b.x * b.y);
        float4 primary = tapeHead(source, uv + float2(mask * (displacement + separation), 0));
        if (primary.a <= 0) return primary;
        float2 head = uv + float2(displacement, 0);
        float4 green = tapeHead(source, head + u[4].yz);
        float4 blue = tapeHead(source, head + u[5].yz);
        float3 signal = float3(primary.r, green.g, blue.b);

        float3 first = noiseMap.sample(tile, coords.xy, level(grainLOD)).rgb;
        float3 second = noiseMap.sample(tile, coords.zw, level(grainLOD + log2(0.52f))).gbr;
        if (u[11].y != 0) {
            float3 luma(0.299f, 0.587f, 0.114f);
            first = float3(dot(luma, first));
            second = float3(dot(luma, second));
        }
        float3 grainField = saturate(first * second);
        float3 blended = blendRGB(signal, grainField, int(clamp(u[11].x, 0.0f, 32.0f)));
        signal = mix(signal, blended, 0.1f) + 0.1f * smoothstep(0.7f, 1.0f, grainField);
        float gate = pow(max(0.0001f, u[9].x), 0.2f) * min(a.x, b.x);
        if (u[3].x >= 0.001f && gate >= 0.9f) {
            float dropout = a.y * b.y;
            signal += dropout * (u[10].x != 0 ? 1 - 2 * signal : float3(1));
        }
        return float4(primary.a * max(float3(0), mix(primary.rgb, signal, mask * strength)), primary.a);
    }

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
    \(SurfaceGlitter.source)
    \(WaterOverlay.source)

    bool isWarp(int mode) { return mode <= 4 || mode == 10 || mode == 11 || mode == 21 || mode == 34 || mode == 36; }

    float2 warpUV(float2 uv, float2 extent, constant float4 *u, texture2d<float> mask,
                  texture2d<float> map, texture2d<float> direction) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        int mode = int(u[0].x), flags = int(u[0].w);
        float t = u[0].y * u[1].x, strength = u[2].x * u[0].z;
        float2 screen = uv;
        bool projectWater = (mode == 2 || mode == 4) && all(u[4].yz > 0);
        if (projectWater) {
            uv = (screen - 0.5f) * u[4].yz + 0.5f;
            extent /= u[4].yz;
            if (any(uv < 0) || any(uv > 1)) return screen;
        }
        float weight = (flags & 1) ? saturate(mask.sample(edge, uv).r) : 1;
        float2 v = float2(cos(u[4].x), sin(u[4].x));
        float2 aspect = float2(extent.y / extent.x,1);
        float2 shift = 0;
        if (mode <= 3) {
            if (mode != 1 && weight == 0) return screen;
            shift = paintedMotion(uv, extent, u, mask, map, v, strength);
            if (mode == 1) weight = 1;
        } else if (mode == 4) {
            if (weight == 0 || strength == 0) return screen;
            if ((flags & 2) != 0) {
                float2 normal = waterNormal(uv,extent,u,map).xy;
                shift = float2(normal.x,-normal.y) * (strength * strength);
            } else {
                // A loose scene may not include the normal field.
                float2 p = uv * float2(1,u[6].x) * u[3].x;
                shift = sin(p * 40 + t) * strength * aspect * 0.035f;
            }
        } else if (mode == 36) {
            if (weight == 0 || strength == 0) return uv;
            shift = overlayWaves(uv, aspect, u[3].x, strength, u[1].x);
        } else if (mode == 34) {
            // The field scrolls horizontally regardless of the direction
            // of displacement. Its coordinates use the layer's top edge.
            if (weight == 0 || !(flags & 2)) return uv;
            float2 position = float2(uv.x * u[5].x / aspect.x, uv.y - 1) * u[3].x;
            position.x += t;
            if (!all(isfinite(position))) return uv;
            float offset = map.sample(tile,position).r * 2 - 1;
            shift = -v.yx * (offset * strength);
            // A second mask lookup at the displaced position prevents
            // details outside the painted area from leaking into it.
            if (flags & 1) weight *= mask.sample(edge,uv + shift * weight).r;
        } else if (mode == 11) {
            shift = u[6].xy;
        } else if (mode == 10) {
            // Work in image coordinates measured from the top edge. Only
            // the narrow feather band fades the twist at its outer radius.
            float radius = u[3].x;
            if (radius <= 0 || strength == 0 || u[5].z == 0) return screen;
            float2 top(uv.x, 1 - uv.y);
            float2 axis = u[5].xy;
            float2x2 basis(axis, float2(-axis.y, axis.x));
            float ratio = max(0.00001f, u[8].x);
            float2 p = basis * ((top - u[4].xy) / aspect);
            p.x *= ratio;
            float r = length(p);
            float feather = max(0.0f, u[7].x);
            if (r >= radius + feather + 0.00001f || r == 0) return screen;
            float radialFactor = u[10].x != 0 ? radius / r : r / radius;
            float angle = strength * u[5].z * radialFactor;
            float2 q = cos(angle) * p + sin(angle) * float2(-p.y, p.x);
            q.x /= ratio;
            float2 sample = u[4].xy + aspect * (transpose(basis) * q);
            if (u[11].x != 0) sample = fract(sample);
            shift = (sample - top) * float2(1,-1);
            weight = 1 - smoothstep(radius - feather, radius + feather + 0.00001f, r);
        } else if (mode == 21) {
            float2 radial = uv - 0.5;
            // The camera has already applied mouse influence and shake.
            float2 eye = u[11].xy - 0.5f;
            if (u[4].x < 0.5) {
                float depth = flags & 2 ? map.sample(edge,uv).r : 0;
                shift = (eye - radial) * u[2].xy * 0.08 * (2 * depth - 1);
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
                float divisor = max(0.1f, (1 + margin) * (0.5f + 0.5f * u[5].x));
                float2 start = 0.5 + radial / divisor - axis * lateral * u[3].x;
                float2 ray = axis * weight * (lateral + radial * (sensitivity * blend));
                // Missing depth is a black texture. The ray travels all
                // the way to the far plane, including the camera offset.
                if (!(flags & 2)) return all(isfinite(start + ray)) ? start + ray : uv;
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
        // Transform only the displacement back. Reprojecting the backdrop
        // itself would crop the artwork twice and move it under a zero mask.
        if (projectWater) shift /= u[4].yz;
        float2 mapped = screen + shift * weight;
        return all(isfinite(mapped)) ? mapped : screen;
    }

    // Scale counts repeats of a fine grain field across the image, not
    // the width of a square pixel block. Keep the field isotropic.
    float3 filmSignal(float2 uv, float2 extent, constant float4 *u, texture2d<float> map) {
        constexpr sampler repeatNoise(coord::normalized, address::repeat, filter::linear);
        float4 coords = filmCoordinates(uv, extent, u[3].x, fract(u[0].y * u[1].x));
        float2 pos = coords.xy, second = coords.zw;
        float3 signal, detail;
        if (int(u[0].w) & 2) {
            signal = map.sample(repeatNoise, pos).rgb;
            detail = map.sample(repeatNoise, second).gbr;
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
        return u[4].x <= 0 ? float3(1) : pow(saturate(signal * detail), float3(min(u[4].x, 16.0f)));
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
            if (base.a > 0 && weight > 0) {
                float3 field = filmSignal(uv, extent, u, map);
                float3 color = blendRGB(base.rgb / base.a, field, int(clamp(u[6].x,0.0f,32.0f)));
                result.rgb = max(float3(0),mix(base.rgb,base.a * color,clamp(strength,0.0f,5.0f) * weight));
                weight = 1;
            }
        } else if (mode == 6) {
            if (u[9].z != 0) {
                // Legacy opacity controls use the bounds as endpoint values.
                float wave = 0.5f + 0.5f * sin(t + u[4].x);
                float level = pow(saturate(wave),clamp(u[5].x,0.01f,16.0f));
                return base * mix(1.0f, saturate(mix(u[3].x,u[3].y,level)), weight * saturate(strength));
            }
            // Spectrum input replaces the oscillator, including its gain and
            // noise. The time-driven pass samples one noise value per frame.
            float drive = u[0].z;
            if (u[9].w == 0) {
                float wave = 0.5f - 0.5f * cos(t + u[4].x);
                float envelope = u[3].x == u[3].y ? step(u[3].x, wave) : smoothstep(u[3].x, u[3].y, wave);
                float energy = envelope * clamp(strength,0.0f,64.0f);
                if ((flags & 2) && u[10].x != 0) {
                    energy += u[10].x * map.sample(tile, u[0].y * u[11].xy).r;
                }
                drive = pow(clamp(energy,0.0f,64.0f),clamp(u[5].x,0.0f,16.0f));
            }
            if (u[9].x != 0) {
                int blend = int(u[9].y);
                float3 rgb = base.rgb / max(base.a, 1e-6f);
                float3 low = rgb * u[6].rgb;
                float3 high = blendRGB(low, rgb * u[7].rgb, blend);
                if (blend == 9) high = min(high, float3(1));
                float factor = blend == 5 || blend == 10 ? 1.0f : drive;
                result.rgb = base.a * max(float3(0), mix(low,high,factor));
            }
            if (u[8].x != 0) result *= min(drive, 1.0f / max(base.a, 1e-6f));
        } else if (mode == 20) {
            // Compare straight RGB. Write alpha is the fraction of the keyed
            // pixels to keep. The layer and the returned pixel are premultiplied.
            float3 error = abs(base.rgb / max(base.a, 1e-6f) - u[3].xyz);
            float edge = clamp(u[1].x, 0.0f, 3.0f) + 0.001f;
            float outside = smoothstep(edge, edge + 0.001f + clamp(u[4].x, 0.0f, 3.0f),
                                       error.r + error.g + error.b);
            float keyed = u[5].x != 0 ? outside : 1.0f - outside;
            result *= 1.0f - keyed * (1.0f - saturate(u[2].x));
            if (u[6].x != 0) result.rgb *= result.a;
        }
        return mix(base, result, saturate(weight));
    }

    // Bilinear filtering alone only covers two source texels per axis.
    // For finer artwork split the footprint around the displaced point,
    // avoiding temporal aliasing without blurring native-size layers.
    float4 warpSample(texture2d<float> source, float2 uv, float2 extent, float coverage = 1) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 size(source.get_width(), source.get_height());
        float2 span = size / extent;
        if (coverage == 0 || all(span <= 2.0f)) return source.sample(edge, uv);
        // At 3:1 each pair weights the center texel by one third and
        // its neighbor by two thirds. At 4:1 all four texels are equal.
        float2 delta = coverage * saturate(2.0f - 4.0f / span) / size;
        float2 other = float2(delta.x, -delta.y);
        return 0.25f * (source.sample(edge, uv + delta) + source.sample(edge, uv - delta)
                      + source.sample(edge, uv + other) + source.sample(edge, uv - other));
    }

    // A single warp never needs to bind 24 map slots or loop through a
    // dynamic array. Small puppets can have dozens of these draws.
    kernel void singleMotion(texture2d<float> source [[texture(0)]], texture2d<float> mask [[texture(1)]],
                             texture2d<float> map [[texture(2)]], texture2d<float> direction [[texture(3)]],
                             texture2d<float, access::write> dest [[texture(4)]],
                             constant float4 *values [[buffer(0)]], constant float4 &grid [[buffer(2)]], uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 extent = float2(dest.get_width(), dest.get_height());
        float2 uv = ((float2(xy) + 0.5f) / extent) * grid.xy + grid.zw;
        // A wave mask changes displacement only. The same bilinear tap
        // must sample both sides, otherwise a painted area loses texture
        // even when the wave is at rest. Foliage keeps its motion filter.
        int mode = int(values[0].x);
        if (mode == 1 && values[11].y > 0) {
            extent.x = values[11].y;
            uv.x = (float(xy.x) + values[11].x + 0.5f) / extent.x;
        }
        bool painted = (int(values[0].w) & 1) != 0;
        float coverage = 1;
        if (painted && mode == 2) coverage = 0;
        if (painted && mode == 3) coverage = smoothstep(0.0f, 0.25f, mask.sample(edge,uv).r);
        float4 color = warpSample(source,warpUV(uv,extent,values,mask,map,direction),extent,coverage);
        if (painted && mode == 10) {
            color = mix(warpSample(source,uv,extent), color, saturate(mask.sample(edge,uv).r));
        }
        dest.write(all(isfinite(color)) ? clamp(color,0.0f,64.0f) : source.sample(edge,uv),xy);
    }

    // Pure displacement chains share one source lookup. Avoid
    // reserving the color kernel's per-pixel stack of eight positions.
    kernel void surfaceMotion(texture2d<float> source [[texture(0)]],
                              array<texture2d<float>, 24> maps [[texture(1)]],
                              texture2d<float, access::write> dest [[texture(25)]],
                              constant float4 *values [[buffer(0)]], constant uint &length [[buffer(1)]],
                              constant float4 &grid [[buffer(2)]], uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 extent = float2(dest.get_width(), dest.get_height());
        float2 uv = ((float2(xy) + 0.5f) / extent) * grid.xy + grid.zw;
        if (int(values[0].x) == 1 && values[11].y > 0) {
            extent.x = values[11].y;
            uv.x = (float(xy.x) + values[11].x + 0.5f) / extent.x;
        }
        bool paint = int(values[0].x) == 26;
        for (int i=int(length)-1; i>=int(paint); --i) {
            uv = warpUV(uv, extent, values + 12*i, maps[3*i], maps[3*i+1], maps[3*i+2]);
            uv = clamp(uv, 0.5f/extent, 1-0.5f/extent);
        }
        float4 color = warpSample(source,uv,extent);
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
        // A reflected image can be displaced immediately by a wave.
        // Sample the mask and both sources at the displaced coordinate
        // to avoid interpolating the reflected detail twice.
        if (mode == 19) return reflectedSurface(uv, base, source, u, weight * saturate(strength));
        if (mode == 5) {
            // Like shake, the painted vector uses an upper-left origin.
            float2 flow = (flags & 1) ? (surfaceVector(matte, flags) - 0.498f) * float2(2,-2) : float2(0);
            float2 travel = flow * (0.1f * strength);
            float2 noiseUV = float2(uv.x,uv.y - 1) * u[3].x;
            float phase = (flags & 2) ? map.sample(tile,noiseUV).r : 0.5f;
            float3 first = u[5].xyz;
            if (u[5].w > 0) {
                first.z = smoothstep(max(0.0f, phase - 0.5f), min(1.0f, phase + 0.5f), first.z);
            }
            if (u[11].y > 0) {
                uv.x = uv.x * u[11].z + u[11].w;
                travel.x *= u[11].z;
            }
            result = flowPair(source,uv,travel,first);
            if ((flags & 2) && u[5].w == 0) {
                float amount = smoothstep(0.2f,0.8f,phase);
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
        float4 color = warpSample(source,uv,extent);
        for (uint i=0; i<length; ++i) {
            constant float4 *u = values + 12*i;
            if (i == 0 && int(u[0].x) == 1 && (int(u[0].w) & 4)) {
                float2 position = warpUV(positions[0],extent,u,maps[0],maps[1],maps[2]);
                float coverage = saturate(maps[2].sample(edge,position).r);
                color = mix(warpSample(source,positions[0],extent), warpSample(source,position,extent), coverage);
            } else if (i == 0 && (int(u[0].x) == 5 || int(u[0].x) == 14 || int(u[0].x) == 19)) {
                float4 mixed = spatial(uv,source,maps[0],maps[1],u,color);
                if (all(isfinite(mixed))) color = clamp(mixed,0.0f,64.0f);
            } else if (i == 0 && int(u[0].x) == 12) {
                float weight = (int(u[0].w) & 1) ? saturate(maps[0].sample(edge,uv).r) : 1;
                color = tapeSample(source, maps[1], uv, extent, u, weight);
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
                          constant uint *active [[buffer(2)]], uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        float2 size = float2(target.get_width(), target.get_height());
        float2 uv = (float2(xy) + 0.5) / size;
        uint2 cell = min(uint2(31), uint2(uv * 32));
        if ((active[cell.y] & (1u << cell.x)) == 0) {
            target.write(float4(0), xy);
            return;
        }
        bool godRays = int(u[0].x) == 9;
        bool coloredShine = !godRays && u[11].w != 0;
        float4 light = 0;
        if (stage == 0) {
            int flags = int(u[0].w);
            float4 pixel = input.sample(edge, uv);
            float threshold = saturate(u[7].x);
            float matte = (flags & 1) ? saturate(mask.sample(edge, uv).r) : 1;
            bool noisy = (flags & 2) && u[8].x > 0;
            float modulation = 1;
            if (u[11].w > 0) {
                // In the five-pass path RGB is premultiplied once at input.
                // The animated field gates coverage independently, so a
                // later high-gain cast can still saturate the color buffer.
                float brightness = dot(pixel.rgb, float3(0.11f, 0.59f, 0.30f));
                if (brightness >= threshold) {
                    light = float4(pixel.rgb, 1) * matte;
                    if (u[8].y != 0) {
                        float coverage = pixel.a;
                        if (noisy) {
                            float drift = u[0].y * u[1].x;
                            float2 surfaceUV = float2(uv.x, 1.0f - uv.y);
                            float2 scale = u[9].x * float2(1, -1);
                            float2 broad = scale * (surfaceUV + drift);
                            float2 fine = scale * (surfaceUV * float2(-0.633f, 0.633f)
                                                   + drift * float2(0.5f, -0.5f));
                            float clouds = noise.sample(tile, broad).r * noise.sample(tile, fine).r;
                            coverage *= max(0.0f, 1.0f - u[8].x * (1.0f - clouds));
                        }
                        if (godRays) coverage = smoothstep(0.5f-u[11].y, 0.5f+u[11].y, coverage);
                        light.a *= coverage;
                    }
                }
            } else {
                // Single-pass custom effects use a scalar intensity field.
                if (noisy) {
                    float2 coord = uv * u[9].x + u[0].y * u[1].x * float2(1, -1);
                    float field = noise.sample(tile, coord).r;
                    float amount = clamp(u[8].x, 0.0f, 2.0f);
                    if (godRays) {
                        float cover = field * noise.sample(tile, -coord.yx).r;
                        modulation = smoothstep(0.5f-u[11].y, 0.5f+u[11].y, mix(1.0f, cover, amount));
                    } else {
                        modulation = max(0.0f, mix(1.0f, field, amount));
                    }
                }
                if (godRays) {
                    float luma = dot(pixel.rgb, float3(0.2126, 0.7152, 0.0722));
                    if (luma > threshold) light = pixel * (matte * modulation);
                } else {
                    float peak = max(pixel.r, max(pixel.g, pixel.b)) / max(pixel.a, 0.0001f);
                    light.r = saturate((peak - threshold) / max(1 - threshold, 0.0001f)) * pixel.a * matte * modulation;
                }
            }
        } else if (stage == 1) {
            int taps = clamp(int(u[10].z), 1, 50);
            int edges = clamp(int(u[10].w), 1, 16);
            // Both five-pass effects include a zero-weight endpoint. The
            // nonzero weights and sample positions span count - 1 intervals.
            if (u[11].w > 0) taps = max(1, taps - 1);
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
                float2 axis = coloredShine ? float2(-sin(angle), -cos(angle)) : float2(cos(angle), sin(angle));
                path = axis * (u[3].x * (coloredShine ? 0.5f * size.x : size.y));
            }
            // Integrate identical triangular weights along each spoke.
            // Rotate in pixels so aspect ratio cannot change the angle.
            float turn = 2 * M_PI_F / edges;
            float2 rot = float2(cos(turn), sin(turn));
            light = input.sample(edge, uv) * float(taps * edges);
            for (int ray = 0; ray < edges; ++ray) {
                float2 stride = (godRays ? path : path / size) / float(taps);
                for (int i = 1; i < taps; ++i) {
                    light += input.sample(edge, uv + stride * float(i)) * float(taps - i);
                }
                path = path * rot.x + float2(-path.y, path.x) * rot.y;
            }
            float total = 0.5f * float(taps * (taps + 1) * edges);
            // Each stock spoke contributes independently. The render
            // target clamps color and coverage before the two blur passes.
            float gain = coloredShine ? 1.5f * edges : (godRays ? 1.5f : 1.0f);
            light *= u[2].x * u[0].z * gain / total;
            if (u[11].w > 0) light.rgb *= u[6].rgb;
        } else {
            float2 blur = godRays ? u[10].xy : u[5].xy;
            float2 step = (stage == 2 ? float2(blur.x,0) : float2(0,blur.y)) / size;
            if (u[11].w > 0) {
                const float weights[] = {1, 0.882497f, 0.606531f, 0.324652f, 0.135335f, 0.043937f, 0.011109f};
                int radius = clamp(int(u[11].w), 1, 6);
                light = input.sample(edge,uv);
                float total = 1;
                for (int i = 1; i <= radius; ++i) {
                    float weight = radius == 1 ? 0.5f : weights[i];
                    float2 delta = float(i) * step;
                    light += weight * (input.sample(edge,uv + delta) + input.sample(edge,uv - delta));
                    total += 2 * weight;
                }
                light /= total;
            } else {
                // Binomial filter using bilinear pairs on each side of the center.
                light = input.sample(edge,uv) * 70;
                for (float direction = -1; direction <= 1; direction += 2) {
                    light += input.sample(edge,uv + direction * step * (4.0f/3.0f)) * 84;
                    light += input.sample(edge,uv + direction * step * (28.0f/9.0f)) * 9;
                }
                light /= 256;
            }
        }
        target.write(all(isfinite(light)) ? clamp(light, 0.0f, 64.0f) : float4(0), xy);
    }

    \(MetalLayerFilters.source)
    \(MetalWorkshopLens.source)
    \(MetalSwing.source)

    \(SurfaceShimmer.source)

    \(MetalLightShafts.source)
    \(DepthShimmer.source)

    float cloudNoise(float2 p, float drift, float lod) {
        float amplitude = 0.53f, value = 0;
        for (int oct = 0; oct < 4; oct++) {
            float2 q = p * 4, corner = floor(q), f = smoothstep(0.0f, 1.0f, fract(q));
            float a = mix(grain(corner), grain(corner+float2(1,0)), f.x);
            float b = mix(grain(corner+float2(0,1)), grain(corner+1), f.x);
            value += amplitude * mix(mix(a,b,f.y), 0.5f, saturate(lod + oct - 3.0f));
            p = p * 2.17f + 0.13f * drift;
            amplitude *= 0.5f;
        }
        return value;
    }

    constant int filterMode [[function_constant(0)]];
    kernel void surface(texture2d<float> source [[texture(0)]], texture2d<float> mask [[texture(1)]],
                        texture2d<float> map [[texture(2)]], texture2d<float> direction [[texture(3)]],
                        texture2d<float, access::write> dest [[texture(4)]],
                        constant float4 *u [[buffer(0)]], uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        float2 extent = float2(dest.get_width(), dest.get_height());
        float2 uv = (float2(xy) + 0.5) / extent;
        int mode = is_function_constant_defined(filterMode) ? filterMode : int(u[0].x);
        float2 sourceUV = uv;
        if (mode == 5 && u[11].y > 0) {
            extent.x = u[11].y;
            uv.x = (float(xy.x) + u[11].x + 0.5f) / extent.x;
            sourceUV.x = uv.x * u[11].z + u[11].w;
        }
        float4 base = source.sample(edge, sourceUV);
        int flags = int(u[0].w);
        float t = u[0].y * u[1].x, strength = u[2].x * u[0].z;
        float4 matte = (flags & 1) ? mask.sample(edge, uv) : float4(1);
        float weight = saturate(matte.r);
        float2 v = float2(cos(u[4].x), sin(u[4].x));
        float2 aspect = float2(extent.y / extent.x,1);
        float2 shift = 0;
        float4 result = base;
        if (mode == 44) {
            // Approximate a round aperture on the quarter-size image. A
            // sparse disk distributes samples evenly across three rings.
            float radius = u[1].x * weight;
            if (radius > 0.003f) {
                float power = u[1].y;
                float3 luma = float3(0.2126f,0.7152f,0.0722f) * (0.999f * u[1].z);
                float3 sum = 0;
                float coverage = 0;
                float2 step = 6 * radius * u[2].xy;
                for (int i = 0; i < 37; i++) {
                    float ring = i == 0 ? 0 : i <= 6 ? 1 : i <= 18 ? 2 : 3;
                    float theta = M_PI_F * (i + 0.5f * ring) / max(1.0f, ring * 3);
                    float2 axis = float2(cos(theta), sin(theta)) * (ring / 3);
                    float4 p = source.sample(edge, uv + step * axis);
                    float3 rgb = pow(saturate(p.rgb / max(p.a, 1e-5f)), float3(power));
                    sum += rgb * p.a / (1.0f - dot(rgb,luma));
                    coverage += p.a;
                }
                float3 color = sum / max(coverage + dot(sum,luma), 1e-5f);
                result.rgb = pow(saturate(color), float3(1.0f / power)) * base.a;
            }
            weight = 1;
        } else if (mode == 45) {
            // The CoC map sets a radius. In a partial mask the edges
            // soften continuously instead of retaining a sharp ghost.
            float radius = weight * u[1].x;
            if (radius > 0.008f && base.a > 0) {
                float blend = saturate(min(0.36f * radius, 0.15f) * 9 * u[1].x);
                float4 nearSample = base;
                if (radius < 0.6f && blend < 1) {
                    float2 shift = 3.2f * radius * u[1].x * u[2].xy;
                    float4 sum = 0;
                    for (int i = -2; i <= 2; ++i) {
                        for (int j = -2; j <= 2; ++j) {
                            sum += source.sample(edge, uv + float2(i, j) * shift);
                        }
                    }
                    nearSample = sum / 25;
                }
                float2 step = min(radius * 0.36f, 0.15f) * u[1].x * 3 * u[2].xy;
                float4 farSample = map.sample(edge, uv) * 0.5f;
                farSample += (map.sample(edge, uv + step) + map.sample(edge, uv - step)
                            + map.sample(edge, uv + step * float2(1,-1))
                            + map.sample(edge, uv - step * float2(1,-1))) * 0.125f;
                float4 color = mix(nearSample, farSample, blend);
                result.rgb = color.rgb * base.a / max(color.a, 1e-5f);
            }
            weight = u[1].w;
        } else if (mode == 43) {
            if (matte.g == 0) {
                dest.write(clamp(base, 0.0f, 64.0f), xy);
                return;
            }
            // CIDisplacementDistortion takes forward differences of a
            // height field in red. Positive texture Y points up.
            float height = map.sample(edge, uv).r;
            float2 step = 1.0f / extent;
            float2 displacement = float2(map.sample(edge, fract(uv + float2(step.x, 0))).r - height,
                                         map.sample(edge, fract(uv - float2(0, step.y))).r - height);
            float2 q = uv + displacement * strength / extent;
            float4 layer = source.sample(edge, q);
            result = layer + (1 - layer.a) * direction.sample(edge, q);
            // Match CIBlendWithMask, including non-grayscale maps.
            weight = matte.g;
        } else if (mode == 42) {
            result = source.sample(edge, swingPosition(uv, extent, weight, u));
            weight = 1;
        } else if (mode == 41) {
            result = workshopLens(source, uv, extent, u);
            if (u[0].y != 0) weight = 1 - weight;
        } else if (mode == 40) {
            result = projectedNoise(base, uv, map, direction, u);
            weight = 1;
        } else if (mode == 37) {
            result = depthShimmer(base, map.sample(edge, uv).r, uv, u);
        } else if (mode == 33) {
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
        } else if (mode == 29 && u[6].w != 0) {
            result = nitroField(base, map, uv, u, matte.r);
            weight = 1;
        } else if (mode == 29) {
            result = nitroSample(base, map, uv, u);
            weight = dot(matte.rgb,float3(0.2126,0.7152,0.0722)) * u[5].z;
        } else if (mode == 31) {
            result = combineBlur(base, map, uv, extent, u);
        } else if (mode == 30) {
            result = u[11].w > 0 ? narrowBlur(source, uv, 1 / extent, u[11].xy)
                                 : blurred(map, uv, float2(0, 1/extent.y), u);
        } else if (mode == 5 || mode == 14 || mode == 19) {
            result = spatial(uv,source,mask,map,u,base);
            weight = 1;
        } else if (mode == 7) {
            constexpr sampler point(coord::normalized, address::repeat, filter::nearest);
            float2 p = uv * u[3].xy + float2(u[1].x, u[2].x);
            result = u[3].z > 0 ? source.sample(point,p) : source.sample(tile,p);
        } else if (mode == 8 && u[11].w == 0) {
            float coverage = direction.sample(edge, uv).r;
            float3 glow = coverage * u[6].rgb;
            // Shine belongs to the source matte. Saturate the added light,
            // leaving any extended-range base colors intact.
            int blend = int(u[11].z);
            if (blend == 9) result.rgb += min(glow * base.a, max(float3(0), base.a - base.rgb));
            else if (base.a > 0) {
                // Black is not neutral for every blend mode. Apply the
                // selected blend only where a ray reaches the artwork.
                float3 lit = base.a * blendRGB(base.rgb / base.a, u[6].rgb, blend);
                result.rgb = mix(base.rgb, lit, saturate(coverage));
            }
            weight = 1;
        } else if (mode == 8 || (mode == 9 && u[11].w > 0)) {
            float4 ray = direction.sample(edge, uv);
            int blend = int(u[11].z);
            if (blend == 0) {
                result = float4(ray.rgb * ray.a, ray.a);
            } else {
                float3 straight = base.rgb / max(0.000001f, base.a);
                // Clamp the blend before applying fractional ray coverage.
                // Otherwise faint rays blow out an already bright source.
                float3 lit = blend == 9 ? straight + ray.a * min(ray.rgb, max(float3(0), 1 - straight))
                                        : mix(straight, blendRGB(straight, ray.rgb, blend), ray.a);
                bool additiveShine = mode == 8 && blend == 9;
                result.a = saturate(additiveShine ? max(base.a, ray.a) : base.a + ray.a);
                result.rgb = lit * result.a;
                if (additiveShine && base.a == 0) {
                    // A ray can extend past a glyph into the transparent
                    // margin. Give that texel only its emitted coverage.
                    result.a = saturate(max(result.r, max(result.g, result.b)));
                }
            }
            weight = 1;
        } else if (mode == 9) {
            float4 ray = direction.sample(edge, uv);
            // The cast color and its coverage are blurred together. Tint
            // the light before blending it once through that coverage.
            float3 glow = ray.rgb * u[6].rgb;
            int blend = int(u[11].z);
            if (blend == 9) result.rgb += min(glow, max(float3(0), 1-base.rgb)) * ray.a;
            else result.rgb = mix(base.rgb, blendRGB(base.rgb, glow, blend), ray.a);
            result.a = base.a + (1-base.a) * ray.a;
            weight = 1;
        } else if (mode == 12) {
            result = tapeSample(source, map, uv, extent, u, weight);
            weight = 1;
        } else if (mode == 13) {
            result = pointColor(uv, extent, base, u, mask, map);
            weight = 1;
        } else if (mode == 28) {
            result.rgb = sampledTint(map, u, uv, aspect.x, base.rgb);
            weight = 1;
        } else if (mode == 27) {
            result = sampledGrain(source, map, u, uv, extent.x / extent.y, base, weight);
            weight = 1;
        } else if (mode == 15) {
            // The reveal sprite spans a fraction of the layer width.
            // Its premultiplied red channel already includes its alpha.
            float2 delta = clamp(uv - u[11].xy, -0.5f, 0.5f);
            delta *= float2(1, aspect.x) / max(0.001f, u[1].x);
            float reveal = (flags & 1) ? mask.sample(edge, delta + 0.5f).r
                                       : 1 - smoothstep(0.25f, 0.5f, length(delta));
            if (flags & 4) reveal *= direction.sample(edge, uv).r;
            float4 other = map.sample(edge, uv);
            weight = reveal * strength * other.a;
            float3 from = base.rgb / max(base.a, 0.000001f);
            float3 to = other.rgb / max(other.a, 0.000001f);
            result.rgb = base.a * blendRGB(from, to, int(u[3].x));
        } else if (mode == 16 || mode == 35) {
            float2 sampleAt = uv;
            bool transform = u[10].x != 0;
            bool repeatMap = transform && u[11].x != 0;
            if (transform && mode == 16) {
                // Blend rotates normalized top-down coordinates before
                // converting the source footprint to overlay texels.
                float2 sourceSize = max(float2(1), u[10].zw);
                float2 overlaySize = max(float2(1), u[11].yz);
                float2 topLeft = float2(uv.x, 1 - uv.y);
                float2 local = topLeft - (u[5].xy + 0.5f * overlaySize) / sourceSize;
                float2 spin = float2(dot(local, float2(v.x, -v.y)), dot(local, v.yx));
                sampleAt = 0.5f + spin * float2(1, -1) * sourceSize / (overlaySize * max(abs(u[6].xy), float2(0.001f)));
                if (!repeatMap && any(abs(sampleAt - 0.5f) > 0.5f)) weight = 0;
            } else if (transform) {
                float2 size = max(float2(1),u[10].zw);
                float2 offset = u[5].xy * float2(1,-1);
                float2 local = ((uv - 0.5) * size - offset) / max(abs(u[6].xy),float2(0.001));
                sampleAt = float2(dot(local,float2(v.x,-v.y)),dot(local,v.yx)) / size + 0.5;
                if (!repeatMap && any(abs(sampleAt - 0.5) > 0.5)) weight = 0;
            }
            float4 overlay = repeatMap ? map.sample(tile,sampleAt) : map.sample(edge,sampleAt);
            if (u[9].x > 0) {
                result = composite(base, overlay, u[8].x);
            } else {
                float4 opaque = float4(base.rgb / max(0.000001f, base.a), 1);
                result = composite(opaque, overlay, u[8].x) * base.a;
            }
            // Blend amount interpolates the result of the blend function.
            // Values above unity extrapolate before masking the layer.
            if (mode == 16) result = mix(base, result, strength);
            if (mode == 35) {
                float amount = saturate(strength);
                float reveal = amount;
                float edgeGlow = 0;
                if (flags & 4) {
                    float level = repeatMap ? direction.sample(tile,sampleAt).r : direction.sample(edge,sampleAt).r;
                    float width = clamp(u[1].x, 0.0001f, 1.0f);
                    reveal = smoothstep(saturate(level - width), saturate(level + width), amount);
                    if (amount >= 0.01f && amount <= 0.999f && abs(level - amount) <= width * 0.5f) {
                        edgeGlow = u[1].y;
                    }
                }
                result = mix(base, u[9].x > 0 ? overlay : result, reveal);
                result.rgb = max(float3(0), mix(result.rgb, u[7].rgb * result.a, edgeGlow));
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
            float field;
            if (mode == 17) {
                // Two independently scrolling fields. Speed is measured in
                // layer heights per second, before the two repeat scales.
                // The repeat origin matters for fractional scales. Convert
                // into layer coordinates before scrolling, then back to the
                // texture orientation when looking up the repeated field.
                float2 point(uv.x, 1.0f - uv.y);
                float2 repeatScale(extent.x / extent.y, -1.0f);
                float2 fine = (point + t) * u[3].xy * repeatScale;
                float2 broad = (point + u[1].y * u[0].y) * u[3].zw * repeatScale;
                // Rotate the second sample a quarter turn about the tile origin.
                broad = float2(broad.y, -broad.x);
                float lod = clamp(u[7].x, 0.0f, 5.0f);
                if (flags & 2) {
                    constexpr sampler sky(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
                    field = map.sample(sky, fine, level(lod)).r * map.sample(sky, broad, level(lod)).r;
                } else {
                    field = cloudNoise(fine, 0, lod) * cloudNoise(broad, 0, lod);
                }
            } else {
                float2 p = uv * u[3].xy + u[1].xy * u[0].y * 0.1;
                float value = (flags & 2) ? 0.6*map.sample(tile,p).r + 0.4*map.sample(tile,p*1.73 - 0.2*t).r
                                           : cloudNoise(p, t, 0);
                value *= (1.0-uv.y) + u[8].x*sin(uv.x*12+t);
                field = saturate(value) * saturate(value);
            }
            float fade = max(0.001,u[9].x);
            float edgeStart = u[6].x;
            float width = mode == 17 ? fade : max(0.001,u[7].x);
            float amount = smoothstep(edgeStart,edgeStart+width,field);
            float opacity = amount * saturate(strength);
            if (mode == 17) {
                float3 light = mix(u[5].rgb, u[4].rgb, opacity);
                if (u[11].x != 0) light *= field;
                float3 under = base.a > 0 ? base.rgb / base.a : float3(0);
                float3 over = blendRGB(under, light, int(clamp(u[10].x, 0.0f, 32.0f)));
                float coverage = opacity * weight;
                float alpha = u[11].y != 0 ? coverage : base.a;
                result = float4(mix(under, over, coverage) * alpha, alpha);
                weight = 1;
            } else {
                float3 light = mix(u[4].rgb, u[5].rgb, amount);
                result = composite(base, float4(light,1), u[10].x);
                weight *= opacity;
            }
        } else if (mode == 39 && base.a > 0) {
            // The gradient both colors the light and controls its per-channel coverage.
            float3 field = shimmer(uv, u, map, direction);
            float3 light = blendRGB(base.rgb / base.a, field * u[3].rgb, int(clamp(u[11].x, 0.0f, 32.0f)));
            result.rgb = mix(base.rgb, base.a * light, field * strength);
        }
        if (mode == 23) {
            float2 offset = (uv - u[5].xy) / aspect;
            float2x2 axes = float2x2(u[1].zw, float2(-u[1].w, u[1].z));
            float ratio = u[8].x != 0 ? max(0.001f, abs(u[6].x)) : 1;
            float2 p = transpose(axes) * offset;
            p.x /= ratio;
            float radius = abs(u[3].x), feather = max(abs(u[7].x),0.0001);
            float2 q = float2(dot(p,u[1].xy), dot(p,float2(-u[1].y,u[1].x)));
            q.x *= ratio;
            float2 lookup = u[5].xy + (axes * q) * aspect;
            weight *= 1-smoothstep(max(0.0,radius-feather),radius+feather,length(p));
            result = u[9].x != 0 ? source.sample(tile, lookup) : source.sample(edge, lookup);
        }
        if (mode == 25) {
            // Undo the projective transform used to place the beam. A
            // widening trapezoid compresses distances near the emitter.
            float3 p = float3(uv.x, 1-uv.y, 1);
            float z = dot(u[5].yzw, p);
            float2 q = float2(dot(u[3].yzw, p), dot(u[4].yzw, p)) / max(z, 1e-6f);
            if (z > 1e-6f && all(q >= 0) && all(q <= 1)) {
                float4 shaft = lightShaft(q,t,u,map,direction);
                // A direct layer already carries coverage in its RGB. The
                // image effect illuminates the existing layer inside its matte.
                result = u[11].w > 0 || base.a == 0
                    ? shaft + base * (1-shaft.a)
                    : float4(base.rgb + shaft.rgb * base.a, base.a);
            }
        }
        if (mode == 38 && base.a > 0 && weight > 0) {
            result.rgb = base.a * glitterLight(uv, extent, base.rgb / base.a, map, u);
        }
        if (mode == 24 && strength != 0 && weight > 0 && base.a > 0) {
            // Split two channels about the neutral sample. Distances are in
            // texture space, so resizing the effect surface preserves the split.
            float2 center = uv, split;
            float scale = 0.01f * strength;
            float fade = saturate(u[1].x);
            // The editor measures centers and angles from the top edge.
            // Reflect both the origin and the direction of rotation in CI.
            float2 origin(u[3].x, 1.0f - u[3].y);
            float2 radius = uv - origin;
            if (u[5].x == 3) {
                // The two lens curvatures have different magnitudes. Apply
                // their mean to the midpoint and their difference to the split.
                float2 lens = (uv - 0.5f) * (1 - 1.25f * scale);
                float2 bend = lens * (scale * dot(lens,lens));
                center = 0.5f + lens + 6 * bend;
                split = 14 * bend;
            } else if (u[5].x == 1) {
                float2 axis(-v.y, -v.x);
                split = axis * scale * mix(1.0f, 2 * abs(dot(radius,axis)), fade);
            } else {
                float distance = scale * (fade + (1 - fade) / (2 * length(radius) + 0.0002f));
                if (u[5].x == 2) {
                    center = origin + radius * cos(distance);
                    split = float2(radius.y, -radius.x) * sin(distance);
                } else {
                    split = radius * distance;
                }
            }
            float4 plus = source.sample(edge,center + split);
            float4 minus = source.sample(edge,center - split);
            // Reapply the unshifted coverage after separating straight RGB.
            float3 a = plus.a > 0 ? plus.rgb * (base.a / plus.a) : float3(0);
            float3 b = minus.a > 0 ? minus.rgb * (base.a / minus.a) : float3(0);
            if (u[6].x == 1) result.gb = float2(b.g, a.b);
            else if (u[6].x == 2) result.rg = float2(b.r, a.g);
            else result.rb = float2(a.r, b.b);
        }
        if (isWarp(mode)) {
            float2 position = warpUV(uv, extent, u, mask, map, direction);
            result = source.sample(edge,position);
            if (mode == 4 && (flags & 2) && u[7].x != 0) {
                float2 ratio = all(u[4].yz > 0) ? u[4].yz : float2(1);
                float2 local = (uv - 0.5f) * ratio + 0.5f;
                if (all(local >= 0) && all(local <= 1)) {
                    float2 normal = waterNormal(local,extent/ratio,u,map).xy;
                    result.rgb += result.a * waterHighlight(local,normal,u);
                }
            }
            weight = mode == 1 && (flags & 4) ? direction.sample(edge,position).r : 1;
        } else if (mode == 6 || mode == 20 || mode == 26) {
            result = pointColor(uv, extent, base, u, mask, map);
            weight = 1;
        }
        float4 pixel = mix(base,result,saturate(weight));
        pixel = all(isfinite(pixel)) ? clamp(pixel,0.0,64.0) : base;
        if (mode == 30 && u[11].z > 0) {
            // Resolve exactly as a normal SceneCanvas overlay. Preserve
            // the half-float boundary between the two operations.
            pixel = float4(half4(pixel));
            pixel += base * (1 - pixel.a);
        }
        dest.write(pixel, xy);
    }
    """
}

/// Conservative support of a static R8 shine mask. A bit is set for any
/// nonzero texel in a 32 by 32 grid. Keep the original sample locations
/// and skip only regions beyond the reach of every ray and blur tap.
struct ShineMask {
    static let full = [UInt32](repeating: .max, count: 32)
    private var rows = [UInt32](repeating: 0, count: 32)
    private let width, height: Int

    init?(_ image: CIImage) {
        guard let cg = image.cgImage, cg.bitsPerPixel == 8, cg.bitsPerComponent == 8,
              cg.colorSpace == CGColorSpaceCreateDeviceGray(), cg.alphaInfo == .none,
              (64...2048).contains(cg.width), (64...2048).contains(cg.height),
              image.extent == CGRect(x: 0, y: 0, width: cg.width, height: cg.height),
              cg.bytesPerRow >= cg.width, let data = cg.dataProvider?.data,
              CFDataGetLength(data) / cg.height >= cg.bytesPerRow, let bytes = CFDataGetBytePtr(data) else { return nil }
        width = cg.width
        height = cg.height
        for y in 0..<height {
            let start = bytes + y * cg.bytesPerRow
            let row = (2 * (height - y) - 1) * 16 / height
            for x in 0..<width where start[x] != 0 {
                rows[row] |= 1 << ((2 * x + 1) * 16 / width)
            }
        }
    }

    func coverage(_ u: [SIMD4<Float>], size: CGSize) -> [UInt32] {
        guard u.count == 12, Int(u[0].w) & 1 != 0, u[11].w > 0,
              u[0].x == Float(SurfaceEffect.Kind.shine.rawValue),
              size.width >= CGFloat(width) / 4, size.height >= CGFloat(height) / 4 else { return Self.full }
        // Spokes rotate in pixel space. Include both separable filter
        // footprints, bilinear taps and the original mask's texel width.
        let reach = abs(CGFloat(u[3].x)) * size.width * 0.5
        func margin(_ scale: Float, _ dimension: CGFloat, _ mask: Int) -> Int {
            let radius = reach + 6 * abs(CGFloat(scale)) + 4
            return Int(ceil(min(1, radius / dimension + 2 / CGFloat(mask)) * 32))
        }
        let dx = margin(u[5].x, size.width, width), dy = margin(u[5].y, size.height, height)
        var result = [UInt32](repeating: 0, count: 32)
        for (i, row) in rows.enumerated() where row != 0 {
            var bits = row
            for shift in 1...dx { bits |= (row << shift) | (row >> shift) }
            for j in max(0, i - dy)...min(31, i + dy) { result[j] |= bits }
        }
        return result
    }
}
