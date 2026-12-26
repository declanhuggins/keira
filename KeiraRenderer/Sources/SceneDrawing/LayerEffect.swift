// SPDX-License-Identifier: MIT

import CoreImage
import CoreImage.CIFilterBuiltins

/// An allowlist of local operations. Effect files and shader strings are never executed.
struct LayerEffect {
    private enum Operation: String {
        case blur, bloom, tint, opacity, brightness, contrast, saturation, hue, pixelate, vignette
        case scroll, spin, shake, pulse, waterwave, motionblur, radialblur, sharpen
        case fisheye, pinch, whirl, chromaticaberration, mirror, custom
    }

    private let operation: Operation
    private let visible: Track
    private let amount: Track
    private let radius: Track
    private let speed: Track
    private let tint: Track
    private var tintMode = 30
    private let mask: Texture?
    private let programs: [MaterialStep]
    private let angle: Track
    private let center: Track
    private let wavelength: Track

    private var surface: SurfaceEffect?
    private var following: [SurfaceEffect] = []
    private var filter: WorkshopFilter?
    private var audioBars: WorkshopAudioBars?
    private var colorGrade: WorkshopColorGrade?
    private var gradient: WorkshopGradient?
    private var lens: WorkshopLens?
    private var trail: TemporalBlur?
    private var fluid: FluidEffect?
    private var coarseBlur: CompositionBlur?
    private var blurScale: Track?
    private var verticalBlurScale: Track?
    var requiresCompletion: Bool {
        // Other Core Image filters only build lazy graphs. Foreign fragment
        // queues, fluid simulation and history reads consume the pixels now.
        !programs.isEmpty || trail != nil || fluid != nil
    }
    var generatesAudioBars: Bool { audioBars != nil }
    var usesQuarterBlur: Bool { coarseBlur != nil }
    var paintMaskSize: CGSize? {
        operation == .opacity || operation == .tint ? mask?.first.extent.size : nil
    }
    func usesMotionBlur(at time: Double) -> Bool { trail != nil && visible.at(time).x != 0 }
    var isPreciseBlur: Bool { verticalBlurScale != nil }
    var usesWaterCaustics: Bool { surface?.isWaterCaustics == true }
    func castsShine(at time: Double) -> Bool { surface?.isStockShine == true && visible.at(time).x != 0 }
    func castsRays(at time: Double) -> Bool { surface?.isStockRay == true && visible.at(time).x != 0 }

    /// A full-texel Gaussian on both axes before Shine already smooths
    /// glyph coverage. A second mip reduction smears narrow strokes into
    /// the glow. Keep normal filtering for masks and sub-texel kernels.
    static func prefilteredCaption(_ effects: [LayerEffect], at time: Double) -> Bool {
        guard effects.count == 2, effects[1].castsShine(at: time) else { return false }
        let blur = effects[0]
        guard blur.mask == nil, blur.visible.at(time).x != 0,
              let x = blur.blurScale, let y = blur.verticalBlurScale,
              x.isConstant, y.isConstant else { return false }
        return abs(x.at(time).x) >= 1 && abs(y.at(time).y) >= 1
    }
    var startsWithShake: Bool { surface?.isShake == true }
    var isSurfacePass: Bool { surface != nil }
    var isSinglePaintedWave: Bool { following.isEmpty && surface?.isPaintedWave == true }
    var usesCursorRipple: Bool { filter?.ripple != nil }
    func shadesTextOpacity(at time: Double) -> Bool {
        filter?.kind == .nitro && filter?.map != nil && visible.at(time).x != 0
    }
    var usesXRay: Bool { surface?.isXRay == true }
    func clearsSilentBars(at time: Double) -> Bool {
        audioBars?.hasBaseline(at: time) == false && visible.at(time).x != 0
    }

    // These operations only remap samples, so a silent bar generator
    // followed by one of them still contributes exactly transparent black.
    var preservesSilence: Bool {
        guard programs.isEmpty, following.isEmpty, filter == nil else { return false }
        if let surface { return surface.isScroll || operation == .fisheye }
        return operation == .fisheye || operation == .scroll
    }

    var isFixedImageFilter: Bool {
        isStatic && independentOfCanvas && referenceID == nil && fragmentCount == 0 && !usesSpectrum
    }
    var directLight: Bool { surface?.directLight == true }
    var usesProjectedNoise: Bool { filter?.usesProjectedNoise == true }
    // These filters can read the local capture of a copied composition.
    var acceptsLocalBackdrop: Bool {
        guard let filter else { return false }
        return [.refraction, .backgroundblend, .clippingmask].contains(filter.kind) && filter.referenceID == nil
    }
    var independentOfCanvas: Bool { programs.isEmpty && filter?.independentOfCanvas != false }
    var referenceID: Int? { surface?.referenceID ?? filter?.referenceID }
    var usesSpectrum: Bool { audioBars != nil || surface?.usesSpectrum == true || filter?.usesSpectrum == true || following.contains(where: \.usesSpectrum) }
    var passCount: Int { fluid == nil ? max(1, programs.count) : FluidEffect.passCount }
    var canAlignWarp: Bool {
        guard let surface, surface.canAlignWarp, referenceID == nil else { return false }
        return following.allSatisfy(\.canAlignWarp)
    }

    func samplesSource(at scale: CGFloat) -> Bool {
        visible.isConstant && visible.at(0).x != 0 && surface?.samplesSource(at: scale) == true && referenceID == nil
    }

    var fragmentCount: Int {
        let native = surface != nil || fluid != nil || coarseBlur != nil || verticalBlurScale != nil || usesCursorRipple || filter?.kind == .swing
        let nitro = filter?.kind == .nitro && filter?.map != nil
        return programs.count + (native || usesProjectedNoise || nitro ? 1 : 0)
    }

    /// Two consecutive unconditional Metal passes keep just the second
    /// texture in the lazy canvas. The first texture is only a temporary
    /// input. Charge both to the frame's pixel budget in all cases.
    static func retainedPasses(_ effects: [LayerEffect]) -> Int {
        var total = 0, previousSurface = false, throughTrail = false
        for effect in effects {
            let unconditional = effect.visible.isConstant && effect.visible.at(0).x != 0 && effect.referenceID == nil
            let materializes = effect.surface != nil && unconditional
            // An intervening temporal pass retains its own history. The
            // next unconditional shader consumes the lazy mix, releasing
            // the first surface. Never cross a second trail or a bypass.
            if previousSurface && !throughTrail && effect.trail != nil && unconditional {
                total += effect.passCount
                throughTrail = true
                continue
            }
            if previousSurface && materializes && (!throughTrail || effect.surface?.startsChain == true) {
                previousSurface = false
            } else {
                total += effect.passCount
                previousSurface = materializes
            }
            throughTrail = false
        }
        return total
    }

    var isStatic: Bool {
        guard audioBars == nil, trail == nil, fluid == nil, blurScale?.isConstant != false,
              verticalBlurScale?.isConstant != false, visible.isConstant,
              amount.isConstant, radius.isConstant, speed.isConstant,
              tint.isConstant, mask?.isAnimated != true, center.isConstant, wavelength.isConstant,
              angle.isConstant, programs.allSatisfy(\.isStatic) else { return false }
        if let surface { return surface.isStatic && following.allSatisfy(\.isStatic) }
        if let filter { return filter.isStatic }
        if let coarseBlur { return coarseBlur.isStatic }
        if let colorGrade { return colorGrade.isStatic }
        if let gradient { return gradient.isStatic }
        if let lens { return lens.isStatic }
        switch operation {
        case .spin, .shake, .pulse, .waterwave, .whirl: return speed.at(0).x == 0
        case .scroll: return speed.at(0).x == 0 && speed.at(0).y == 0
        default: return true
        }
    }

    /// Adjacent, always-visible UV distortions and pixel operations can share
    /// one Metal dispatch. Keep reference reads, history, variable visibility,
    /// and neighbourhood filters as barriers in the original paint order.
    static func coalesce(_ effects: [LayerEffect]) -> [LayerEffect] {
        let effects = effects.filter { !$0.visible.isConstant || $0.visible.at(0).x != 0 }
        var passes: [LayerEffect] = []
        guard let owner = effects.lazy.compactMap(\.surface).first(where: \.startsChain) else { return effects }
        for var effect in effects {
            if effect.surface == nil && (effect.operation == .opacity || effect.operation == .tint) {
                effect.surface = SurfaceEffect(paintWith: owner.renderer, color: effect.tint, amount: effect.amount,
                                               mask: effect.mask, mode: effect.tintMode, opacity: effect.operation == .opacity)
            }
            if let surface = effect.surface, effect.visible.isConstant, surface.canFuse,
               let last = passes.indices.last, passes[last].visible.isConstant,
               passes[last].surface?.startsChain == true, passes[last].following.count < 7 {
                passes[last].following.append(surface)
            } else { passes.append(effect) }
        }
        return passes
    }

    // Some saved combine passes spell out the original incoming texture.
    // Resolve only the owner's two scratch buffers, never an arbitrary RT.
    static func isLocalSampler(_ item: Any, layerID: Int?) -> Bool {
        guard let id = layerID, id >= 0, let name = (item as? String)?.lowercased() else { return false }
        let prefix = "_rt_imagelayercomposite_\(id)_"
        return name == prefix + "a" || name == prefix + "b"
    }

    init?(_ original: Object, bindings: Bindings, resources: SceneResources, layerID: Int? = nil) throws {
        visible = try bindings.effectVisibility(original)
        if visible.isConstant && visible.at(0).x == 0 {
            // A disabled pass can still publish shared values. Bind its
            // scripted parameters through the normal typed effect layout,
            // without inserting a draw or merging it into a visible pass.
            let parameters = (original["passes"] as? [Object] ?? []).compactMap { $0["constantshadervalues"] as? Object }
            guard parameters.contains(where: { values in
                values.values.contains { !(($0 as? Object)?["script"] as? String ?? "").isEmpty }
            }) else { return nil }
        }
        let originalPath = try original.text("file")
        let stock = try StockEffectParameters.resolve(original, path: originalPath)
        let effect = try WorkshopEffect.resolve(path: originalPath, effect: stock, resources: resources, layerID: layerID) ?? stock
        let path = try effect.text("file")
        let parts = path.lowercased().split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0] == "effects", parts.last == "effect.json" else {
            throw SceneDrawingError.unsupported("layer effect \(path)")
        }
        let names = ["blurprecise": "blur", "localcontrast": "sharpen", "refract": "refraction"]
        let name = names[String(parts[1])] ?? String(parts[1])
        let operation = parts.count == 3 ? Operation(rawValue: name) ?? .custom : .custom
        self.operation = operation
        let fluidLayout = path.lowercased() == FluidEffect.path
        let authored = try effect.objects("passes", limit: fluidLayout ? FluidEffect.passCount : 16)
        let parameters0 = authored.first?["constantshadervalues"] as? Object ?? [:]
        if parts.count == 3, authored.count == 4, parts[1] == "blur" || parts[1] == "localcontrast" {
            coarseBlur = try CompositionBlur(authored, bindings: bindings, resources: resources, layerID: layerID,
                                             localContrast: parts[1] == "localcontrast")
        } else if fluidLayout {
            fluid = try FluidEffect(effect, passes: authored, resources: resources)
        } else if name == "tintwave", let pass = try SampledEffectLayout.tint.resolve(
            path: originalPath, overrides: authored, resources: resources, bindings: bindings
        ) {
            surface = try SurfaceEffect(kind: .sampledTint, passes: [pass], bindings: bindings, resources: resources)
        } else if parts.count == 3, WorkshopFilter.names.contains(name) {
            filter = try WorkshopFilter(name: name, passes: authored, bindings: bindings, resources: resources, layerID: layerID)
        } else if parts.count == 3, name == "audiobars" {
            audioBars = try WorkshopAudioBars(passes: authored, bindings: bindings)
        } else if parts.count == 3, name == "colorgrading" {
            colorGrade = try WorkshopColorGrade(passes: authored, bindings: bindings, resources: resources)
        } else if originalPath.lowercased() == "effects/blendgradient/effect.json" {
            surface = try SurfaceEffect(kind: .gradientBlend, passes: authored, bindings: bindings, resources: resources)
        } else if parts.count == 3, ["blendgradient", "gradientcolor", "cutoutvignette"].contains(name) {
            gradient = try WorkshopGradient(passes: authored, bindings: bindings, resources: resources)
        } else if parts.count == 3, ["lensflaresun", "depthoffield"].contains(name) {
            lens = try WorkshopLens(passes: authored, bindings: bindings, resources: resources)
        } else if operation == .motionblur, authored.count == 2 {
            trail = try TemporalBlur(authored, bindings: bindings, resources: resources)
        } else if parts.count == 3, let kind = SurfaceEffect.Kind.names[name],
           !(kind == .spin && parameters0["size"] == nil && parameters0["ratio"] == nil && parameters0["center"] == nil),
           !(kind == .fringe && (parameters0["amount"] != nil || parameters0["angle"] != nil)
             && parameters0["centerfalloff"] == nil && authored.first?["combos"] == nil),
           !(kind == .scroll && parameters0["speed"] != nil),
           !(authored.isEmpty && (kind == .pulse || kind == .shake || kind == .scroll)) {
            if kind == .filmgrain, let pass = try SampledEffectLayout.grain.resolve(
                path: path, overrides: authored, resources: resources, bindings: bindings
            ) {
                surface = try SurfaceEffect(kind: .sampledGrain, passes: [pass], bindings: bindings, resources: resources)
            } else {
                surface = try SurfaceEffect(kind: kind, passes: authored, bindings: bindings, resources: resources)
            }
        }
        if surface != nil || filter != nil || audioBars != nil || colorGrade != nil || gradient != nil ||
            lens != nil || trail != nil || fluid != nil || coarseBlur != nil {
            programs = []
            mask = nil
            angle = Track(.zero)
            center = Track(.zero)
            wavelength = Track(.zero)
            amount = Track(.white)
            radius = Track(.zero)
            speed = Track(.zero)
            tint = Track(.white)
            return
        }
        if operation == .custom {
            let definition = try resources.json(path)
            try definition.rejectActive(["fbos", "commands"])
            // The editor can list the local files already referenced by the
            // pass graph. Never use a dependency entry as a lookup path.
            var dependencies = Set<String>()
            if let raw = definition.present("dependencies") {
                if let names = raw as? [String], names.count <= 24,
                   names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 }) {
                    dependencies = Set(names)
                } else {
                    try definition.rejectActive(["dependencies"])
                }
            }
            let declarations = try definition.objects("passes", limit: 8)
            let overrides = try effect.objects("passes", limit: 8)
            guard !declarations.isEmpty, overrides.count <= declarations.count else {
                throw SceneDrawingError.invalid("custom effect passes")
            }
            var programs: [MaterialStep] = []
            for (i, declaration) in declarations.enumerated() {
                try declaration.rejectActive(["target", "bind", "command"])
                let materialPath = try declaration.text("material")
                let material = try resources.json(materialPath)
                dependencies.remove(materialPath)
                let passes = try material.objects("passes", limit: 8)
                guard !passes.isEmpty, programs.count + passes.count <= 8 else {
                    throw SceneDrawingError.budget("custom effect passes")
                }
                for var pass in passes {
                    if i < overrides.count {
                        let update = overrides[i]
                        for key in ["constantshadervalues", "combos"] where update[key] != nil {
                            guard let changed = update[key] as? Object,
                                  let initial = (pass[key] ?? Object()) as? Object else {
                                throw SceneDrawingError.invalid("effect override \(key)")
                            }
                            pass[key] = initial.merging(changed) { _, new in new }
                        }
                        if let textures = update["textures"] { pass["textures"] = textures }
                        try update.rejectActive(["target", "bind", "command"])
                    }
                    programs.append(try MaterialStep(pass, resources: resources, bindings: bindings))
                    if !dependencies.isEmpty {
                        let shader = try pass.text("shader")
                        var path = shader.hasPrefix("shaders/") ? shader : "shaders/" + shader
                        if path.hasSuffix(".frag") { path.removeLast(5) }
                        dependencies.remove(path + ".frag")
                        // The fragment planner only needs a vertex file when
                        // it consumes varyings. Validate a declared peer too.
                        if let peer = dependencies.remove(path + ".vert") {
                            _ = try resources.archive.shaderData(at: peer)
                        }
                    }
                }
            }
            guard dependencies.isEmpty else { throw SceneDrawingError.unsupported("effect dependencies") }
            self.programs = programs
            mask = nil
            angle = Track(.zero)
            center = Track(.zero)
            wavelength = Track(.zero)
            amount = Track(.white)
            radius = Track(.zero)
            speed = Track(.zero)
            tint = Track(.white)
            return
        }
        programs = []
        let passes = authored
        guard passes.count <= 1 || operation == .blur || parts[1] == "localcontrast" else { throw SceneDrawingError.unsupported("effect passes") }
        let pass = passes.first ?? [:]
        let combos = pass["combos"] as? Object ?? [:]
        if operation == .tint {
            guard let mode = Int(exactly: try bindings.scalar(combos, "BLENDMODE", 30)), (0...32).contains(mode) else {
                throw SceneDrawingError.unsupported("tint blend mode")
            }
            tintMode = mode
        }
        // In a masked pass the first sampler is the layer itself. Only one extra
        // grayscale sampler is supported, never a render target or a custom shader.
        var mask: Texture?
        if let raw = pass["textures"] {
            guard let textures = raw as? [Any], textures.count <= 8 else {
                throw SceneDrawingError.invalid("effect textures")
            }
            for (index, texture) in textures.enumerated() {
                if texture is NSNull || texture as? String == "" { continue }
                guard index == 1, let path = texture as? String, !path.hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("effect texture slot \(index)")
                }
                mask = try resources.image(path)
            }
        }
        // The second, vertical pass of precise blur has two implicit inputs
        // (horizontal blur and original art). Its third slot is the painted
        // coverage, applied after filtering both axes.
        if operation == .blur, passes.count == 2, let raw = passes[1]["textures"] {
            guard let textures = raw as? [Any], textures.count <= 8 else {
                throw SceneDrawingError.invalid("blur textures")
            }
            let flags = passes[1]["combos"] as? Object ?? [:]
            if textures.count > 2, try bindings.scalar(flags, "ENABLEMASK", 1) != 0,
               !(textures[2] is NSNull), textures[2] as? String != "" {
                guard mask == nil, let path = textures[2] as? String, !path.lowercased().hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("blur mask")
                }
                mask = try resources.image(path)
            }
        }
        self.mask = mask
        var parameters = parameters0
        for (key, raw) in parameters0 where key.hasPrefix("ui_editor_properties_") {
            let field = key.dropFirst("ui_editor_properties_".count).replacingOccurrences(of: "_", with: "")
            parameters.removeValue(forKey: key)
            if parameters[field] == nil { parameters[field] = raw }
        }
        if parts[1] == "localcontrast" {
            let scales = passes.compactMap { ($0["constantshadervalues"] as? Object)?["scale"] }
            blurScale = try bindings.track(["scale": parameters["scale"] ?? scales.first ?? "2 2"], "scale", .white, count: 2)
            let values = passes.compactMap { ($0["constantshadervalues"] as? Object)?["strength"] }
            parameters = ["strength": values.first ?? 1]
        }
        if operation == .blur, passes.count > 1 {
            let sizes = passes.compactMap { ($0["constantshadervalues"] as? Object)?["scale"] }
            blurScale = try bindings.track(["scale": sizes.first ?? "2 2"], "scale", .white, count: 2)
            if passes.count == 2 {
                // The exported precise blur has one authored spacing per axis.
                verticalBlurScale = try bindings.track(["scale": sizes.last ?? "2 2"], "scale", .white, count: 2)
                _ = try resources.surfaceRenderer()
            }
            parameters = ["strength": 1.0]
        }
        if operation == .fisheye, parameters["distortion"] != nil {
            // The exported diameter is in normalized layer coordinates.
            // Older loose effects instead supply a pixel radius to Core Image.
            guard Set(parameters.keys).isSubset(of: ["center", "distortion", "size"]) else {
                throw SceneDrawingError.unsupported("fisheye parameter")
            }
            surface = try SurfaceEffect(kind: .fisheye, passes: passes, bindings: bindings, resources: resources)
            parameters.removeAll()
        }
        let allowed: Set<String> = ["strength", "amount", "radius", "speed", "color", "alpha", "angle", "center",
                                    "wavelength", "scale", "direction", operation.rawValue]
        if let unknown = parameters.keys.first(where: { !allowed.contains($0) }) {
            throw SceneDrawingError.unsupported("\(operation.rawValue) parameter \(unknown)")
        }
        let argument = [operation.rawValue, "strength", "amount", "alpha", "scale"].first { parameters[$0] != nil }
        amount = try bindings.track(parameters, argument ?? "strength", .white)
        radius = try bindings.track(parameters, "radius", Vector(repeating: 4))
        speed = try bindings.track(parameters, "speed", Vector(1, 0, 0, 0), count: 2)
        tint = try bindings.track(parameters, "color", .white, count: 3)
        angle = try bindings.track(parameters, parameters["angle"] == nil ? "direction" : "angle", .zero)
        center = try bindings.track(parameters, "center", Vector(repeating: 0.5), count: 2)
        wavelength = try bindings.track(parameters, "wavelength", Vector(repeating: 32))
        if operation == .tint && ![0, 2, 30].contains(tintMode) {
            surface = try SurfaceEffect(paintWith: resources.surfaceRenderer(), color: tint, amount: amount,
                                        mask: mask, mode: tintMode, opacity: false)
        }
    }

    func flowInputRegion(_ visible: CGRect, time: Double) -> CGRect? {
        guard following.isEmpty, self.visible.isConstant, self.visible.at(time).x != 0 else { return nil }
        return surface?.flowInputRegion(visible, time: time)
    }

    var translatesComposition: Bool { following.isEmpty && surface?.translatesComposition == true }

    /// A single unmasked scroll, optionally followed by a four-corner
    /// projection, can be sampled directly at the visible mesh fragments.
    static func planeScroll(_ effects: [LayerEffect], at time: Double) -> MeshDraw.Scroll? {
        guard (1...2).contains(effects.count), effects[0].translatesComposition,
              effects.allSatisfy({ $0.visible.isConstant && $0.visible.at(time).x != 0 &&
                  $0.following.isEmpty && $0.referenceID == nil }) else { return nil }
        let phase = effects[0].compositionPhase(at: time)
        guard phase.x.isFinite, phase.y.isFinite else { return nil }
        var result = MeshDraw.Scroll(phase: SIMD2(Float(phase.x), Float(phase.y)))
        if effects.count == 2 {
            guard let rows = effects[1].surface?.planeProjection(at: time) else { return nil }
            result.projection = (rows[0], rows[1], rows[2])
        }
        return result
    }

    func compositionPhase(at time: Double) -> CGPoint {
        guard visible.at(time).x != 0, translatesComposition else { return .zero }
        return surface?.scrollPhase(at: time) ?? .zero
    }

    func scrollExtent(_ bounds: CGRect, time: Double) -> CGRect? {
        guard following.isEmpty, visible.at(time).x != 0 else { return nil }
        return surface?.scrollExtent(bounds, time: time)
    }

    func apply(to input: CIImage, time: Double, canvas: CIImage, spectrum: [Float] = [],
               implicitBarBackdrop: Bool = false, compositeBlur: Bool = false, visiblePlane: CGRect? = nil,
               pointer: CGPoint = CGPoint(x: 0.5, y: 0.5), pointerActive: Bool = true, pointerDown: Bool = false,
               parallaxPointer: CGPoint? = nil, waterProjection: CGSize? = nil,
               previousLayers: [Int: CIImage] = [:], grid: WarpGrid? = nil, target: CGRect? = nil, pointScroll: Bool = false,
               artwork: CIImage? = nil, filtered: Bool = false, sourceTint: Vector = .white,
               normalized: Bool = false, canvasScale: Double = 1, magnification: CGSize = CGSize(width: 1, height: 1),
               artworkSize: CGSize? = nil, renderer: SurfaceRenderer? = nil) throws -> CIImage {
        guard visible.at(time).x != 0 else { return input }
        if let filter {
            return try filter.apply(to: input, time: time, pointer: pointer, pointerActive: pointerActive,
                                    pointerDown: pointerDown, spectrum: spectrum, canvas: canvas,
                                    previousLayers: previousLayers, renderer: renderer)
        }
        if let coarseBlur { return try coarseBlur.apply(input, time: time, magnification: magnification) }
        if let audioBars {
            return try audioBars.apply(to: input, time: time, spectrum: spectrum, implicitBackdrop: implicitBarBackdrop)
        }
        if let colorGrade { return try colorGrade.apply(to: input, time: time) }
        if let gradient { return try gradient.apply(to: input, time: time) }
        if let lens {
            return try lens.apply(to: input, time: time, pointer: pointer, canvasScale: canvasScale,
                                  artworkSize: artworkSize, viewportHeight: canvas.extent.height)
        }
        if let trail { return try trail.apply(to: input, at: time) }
        if let fluid { return try fluid.apply(to: input, time: time, pointer: pointer) }
        if let surface {
            return try surface.apply(to: input, time: time, spectrum: spectrum, pointer: pointer,
                                     parallaxPointer: parallaxPointer, waterProjection: waterProjection,
                                     previousLayers: previousLayers, following: following,
                                     grid: grid, target: target, pointScroll: pointScroll, artwork: artwork, filtered: filtered,
                                     sourceTint: sourceTint, normalized: normalized, artworkSize: artworkSize, visiblePlane: visiblePlane)
        }
        let bounds = input.extent
        let value = amount.at(time).x
        let width = (blurScale.map { track in
            let scale = track.at(time)
            return max(abs(scale.x), abs(scale.y))
        } ?? radius.at(time).x).clamped(to: 0...64)
        let velocity = speed.at(time)
        let phase = (velocity.x * time).truncatingRemainder(dividingBy: 1) * 2 * .pi
        let radians = angle.at(time).x * .pi / 180
        let location = center.at(time)
        let origin = CIVector(x: location.x.clamped(to: -2...3) * bounds.width,
                              y: location.y.clamped(to: -2...3) * bounds.height)
        let result: CIImage
        switch operation {
        case .custom:
            return try programs.reduce(input) { try $1.apply(to: $0, time: time, canvas: canvas) }
        case .pulse:
            result = input.tint(.white * (1 + value * sin(phase)), alpha: 1)
        case .motionblur:
            result = input.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: (width * value).clamped(to: 0...128), kCIInputAngleKey: radians
            ])
        case .radialblur:
            result = input.clampedToExtent().applyingFilter("CIZoomBlur", parameters: [
                kCIInputCenterKey: origin, kCIInputAmountKey: (width * value).clamped(to: -128...128)
            ])
        case .sharpen:
            result = input.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: width, kCIInputIntensityKey: value.clamped(to: 0...8)
            ])
        case .fisheye, .pinch, .whirl:
            let filter = operation == .whirl ? "CIVortexDistortion" :
                (operation == .pinch ? "CIPinchDistortion" : "CIBumpDistortion")
            let argument = operation == .whirl ? kCIInputAngleKey : kCIInputScaleKey
            result = input.clampedToExtent().applyingFilter(filter, parameters: [
                kCIInputCenterKey: origin,
                kCIInputRadiusKey: radius.at(time).x.clamped(to: 1...4096),
                argument: operation == .whirl ? sin(phase) * value.clamped(to: -8...8) : value.clamped(to: -1...1)
            ])
        case .mirror:
            let flip = CGAffineTransform(translationX: bounds.width, y: 0).scaledBy(x: -1, y: 1)
            result = input.transformed(by: flip)
        case .chromaticaberration:
            let offset = value.clamped(to: -128...128)
            func channel(_ color: Vector, _ distance: Double) -> CIImage {
                let shift = CGAffineTransform(translationX: cos(radians) * distance, y: sin(radians) * distance)
                return input.clampedToExtent().transformed(by: shift).tint(color, alpha: 1)
            }
            let red = channel(Vector(1, 0, 0, 1), offset)
            let green = channel(Vector(0, 1, 0, 1), 0)
            let blue = channel(Vector(0, 0, 1, 1), -offset)
            result = red.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
                .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
        case .waterwave:
            let period = wavelength.at(time).x.clamped(to: 2...4096)
            let wave = CIFilter(name: "CIStripesGenerator", parameters: [
                kCIInputCenterKey: CIVector(x: phase * period / (2 * .pi), y: 0),
                "inputColor0": CIColor(red: 0.5, green: 0, blue: 0),
                "inputColor1": CIColor(red: 0.5, green: 1, blue: 0),
                "inputWidth": period / 2, "inputSharpness": 0
            ])
            guard let map = wave?.outputImage else { throw SceneDrawingError.unsupported("wave distortion") }
            result = input.clampedToExtent().applyingFilter("CIDisplacementDistortion", parameters: [
                "inputDisplacementImage": map.transformed(by: CGAffineTransform(rotationAngle: radians)),
                kCIInputScaleKey: value.clamped(to: -128...128)
            ])
        case .blur:
            // Fullscreen precise blur uses framebuffer texels. Other
            // composition filters scale with the authored canvas.
            // Local filters can follow a warp or an upload that reduced
            // the source to its display size. Convert from original texels
            // exactly once, allowing for independent rounding of each axis.
            let step: CGSize
            if verticalBlurScale != nil, let artworkSize, artworkSize.width > 0, artworkSize.height > 0 {
                step = CGSize(width: bounds.width / artworkSize.width, height: bounds.height / artworkSize.height)
            } else {
                let factor = blurScale == nil ? 1 : canvasScale
                step = CGSize(width: factor, height: factor)
            }
            // Precise blur spaces a fixed Gaussian kernel farther apart.
            // Changing sigma instead also changes the peak and loses the
            // characteristic separated samples at large scale settings.
            // Reserve input, intermediate and output, plus the largest
            // permitted mask. Oversized layers keep the lazy CI path.
            let pixels = bounds.width * bounds.height
            if let horizontal = blurScale, let vertical = verticalBlurScale, let renderer,
               bounds == bounds.integral, bounds.origin == .zero, bounds.width <= 16_384, bounds.height <= 16_384,
               3 * pixels + 4096 * 4096 <= 50_331_648 {
                let dx = (abs(horizontal.at(time).x) * step.width).clamped(to: 0...64)
                let dy = (abs(vertical.at(time).y) * step.height).clamped(to: 0...64)
                if dx == 0 && dy == 0 { return input }
                return try renderer.blur(input, sigma: 2, mask: mask, time: time,
                                         spacing: CGSize(width: dx, height: dy), composite: compositeBlur)
            }
            let sigma = (value * width * max(step.width, step.height) * (verticalBlurScale == nil ? 1 : 2)).clamped(to: 0...64)
            // Below this threshold a Gaussian's nearest off-center
            // contribution is below half-precision's smallest subnormal.
            if sigma < 0.1 { return input }
            if let renderer, sigma <= 4, input.extent == input.extent.integral,
               input.extent.origin == .zero, input.extent.width * input.extent.height <= 4_194_304,
               renderer.stream.texture(for: input) != nil {
                return try renderer.blur(input, sigma: sigma, mask: mask, time: time)
            }
            result = input.clampedToExtent().applyingGaussianBlur(sigma: sigma)
        case .bloom:
            result = input.clampedToExtent().applyingFilter("CIBloom", parameters: [
                kCIInputRadiusKey: width, kCIInputIntensityKey: value.clamped(to: 0...4)
            ])
        case .tint:
            let amount = value.clamped(to: 0...1)
            let color = tint.at(time)
            if tintMode == 30 {
                // Default tint uses the brightest source channel as its value.
                let target = input.applyingFilter("CIMaximumComponent").tint(color, alpha: 1)
                result = amount == 1 ? target : input.applyingFilter("CIDissolveTransition", parameters: [
                    kCIInputTargetImageKey: target, kCIInputTimeKey: amount
                ])
            } else if tintMode == 0 {
                // Normal tint interpolates toward the selected color, retaining coverage.
                result = input.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 1 - amount, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 1 - amount, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 1 - amount, w: 0),
                    "inputBiasVector": CIVector(x: amount * color.x, y: amount * color.y, z: amount * color.z, w: 0)
                ])
            } else {
                result = input.tint(Vector.white + (color - Vector.white) * amount, alpha: 1)
            }
        case .opacity:
            result = input.tint(.white, alpha: value)
        case .brightness:
            result = input.tint(.white * value, alpha: 1)
        case .contrast:
            result = input.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: value.clamped(to: 0...4)])
        case .saturation:
            result = input.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: value.clamped(to: 0...4)])
        case .hue:
            result = input.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: value * .pi / 180])
        case .pixelate:
            result = input.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: value.clamped(to: 1...128)])
        case .vignette:
            result = input.applyingFilter("CIVignette", parameters: [
                kCIInputRadiusKey: width, kCIInputIntensityKey: value.clamped(to: 0...4)
            ])
        case .spin:
            let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
                .rotated(by: phase).translatedBy(x: -bounds.midX, y: -bounds.midY)
            result = input.transformed(by: transform)
        case .scroll:
            let x = (velocity.x * time).truncatingRemainder(dividingBy: 1) * bounds.width
            let y = (velocity.y * time).truncatingRemainder(dividingBy: 1) * bounds.height
            let tile = CIFilter.affineTile()
            tile.inputImage = input
            tile.transform = CGAffineTransform(translationX: x, y: y)
            guard let tiled = tile.outputImage else { throw SceneDrawingError.unsupported("scroll") }
            result = tiled
        case .shake:
            let amplitude = value.clamped(to: 0...256)
            let x = sin(phase) * amplitude, y = cos(phase * 3) * amplitude
            result = input.clampedToExtent().transformed(by: CGAffineTransform(translationX: x, y: y))
        }
        let filtered = result.cropped(to: bounds)
        guard let mask else { return filtered }
        let matte = mask.frame(at: time)
        let scale = CGAffineTransform(scaleX: bounds.width / matte.extent.width,
                                      y: bounds.height / matte.extent.height)
        let paint = operation == .opacity || operation == .tint
        // Opacity masks scale coverage even when alpha is one. A black mask
        // removes the layer, whereas a black tint mask restores its input.
        let background = operation == .opacity ? CIImage(color: .clear).cropped(to: bounds) : input
        return filtered.applyingFilter(paint || operation == .blur ? "CIBlendWithRedMask" : "CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: matte.transformed(by: scale)
        ]).cropped(to: bounds)
    }
}
