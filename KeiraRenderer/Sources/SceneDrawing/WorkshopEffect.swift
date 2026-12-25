// SPDX-License-Identifier: MIT

import Foundation

/// Translate only known data layouts into our fixed effects. Dependencies
/// and shader names are descriptive metadata here. No shader data is read.
enum WorkshopEffect {
    private struct Pass {
        let material: String
        let shader: String
        let values: Object
        let flags: Object
        let textures: [Any]

        /// Some exports spell the current input explicitly in the source
        /// sampler. Only the owning layer may use this shorthand.
        func localInput(layerID: Int?) -> Pass {
            guard let layerID, layerID >= 0 else { return self }
            let slot: Int
            switch shader {
            case "crtscanline", "sinewave": slot = 0
            case "blurcombine", "localcontrastcombine": slot = 2
            default: return self
            }
            guard textures.indices.contains(slot), let raw = textures[slot] as? String else { return self }
            let prefix = "_rt_imagelayercomposite_\(layerID)_"
            guard [prefix + "a", prefix + "b"].contains(raw.lowercased()) else { return self }
            var slots = textures
            slots[slot] = NSNull()
            return Pass(material: material, shader: shader, values: values, flags: flags, textures: slots)
        }

        var object: Object {
            ["constantshadervalues": values, "combos": flags, "textures": textures]
        }
    }

    static func resolve(path: String, effect: Object, resources: SceneResources,
                        layerID: Int? = nil) throws -> Object? {
        if path.lowercased() == "effects/blurradial/effect.json" {
            guard let passes = effect["passes"] as? [Object], passes.count == 1,
                  Set(passes[0].keys).isSubset(of: ["id", "constantshadervalues", "textures"]),
                  let values = passes[0]["constantshadervalues"] as? Object, Set(values.keys) == ["center", "scale"],
                  let center = values["center"], let radius = values["scale"] else { return nil }
            var result = effect, pass = passes[0]
            pass["constantshadervalues"] = ["center": center, "radius": radius]
            result["file"] = "effects/radialblur/effect.json"
            result["passes"] = [pass]
            return result
        }
        if path.lowercased() == "effects/tint/effect.json" {
            guard let passes = effect["passes"] as? [Object], passes.count == 1,
                  let flags = passes[0]["combos"] as? Object, Set(flags.keys) == ["HUEMODE"],
                  let values = passes[0]["constantshadervalues"] as? Object,
                  Set(values.keys).isSuperset(of: ["brightness", "colormode", "speedx"]),
                  Set(values.keys).isSubset(of: ["brightness", "colormode", "speedx", "length"]),
                  let textures = passes[0]["textures"] as? [Any], textures.count == 2,
                  textures[0] is NSNull, textures[1] is String else { return nil }
            var result = effect
            result["file"] = "effects/tintwave/effect.json"
            return result
        }
        let parts = path.lowercased().split(separator: "/", omittingEmptySubsequences: false)
        guard (5...11).contains(parts.count), parts.first == "effects", parts.last == "effect.json",
              parts[1] == "workshop", parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        let prefix = parts.dropFirst().dropLast(2).joined(separator: "/") + "/effects/"
        let definition = try resources.json(path)
        try definition.rejectActive(["commands", "command", "script"])
        if let raw = definition.present("dependencies") {
            guard let list = raw as? [String], list.count <= 64,
                  list.allSatisfy({ $0.utf8.count <= 1024 }) else {
                throw SceneDrawingError.invalid("workshop effect dependencies")
            }
        }
        let layout = try definition.objects("passes", limit: 16)
        let authored = try effect.objects("passes", limit: 16)
        // A fixed two-pass history effect may also serialize a transfer of
        // the prior frame between the two declarations. Verify the complete
        // topology here. The operator owns its history and receives no command.
        if layout.count == 3, authored.count == 2 {
            let targets = try definition.objects("fbos", limit: 2)
            guard try isMotionTrail(layout, authored, targets, prefix, resources) else { return nil }
            var result = effect
            result["file"] = "effects/motionblur/effect.json"
            return result
        }
        guard layout.count == authored.count, [1, 2, 4, 5, 7, 16].contains(layout.count) else { return nil }
        let targets = try definition.objects("fbos", limit: 16)
        if layout.count == 2, layout[0]["material"] as? String == "materials/util/effectcomposebackground.json" {
            guard targets.isEmpty, Set(layout[0].keys) == ["compose", "material"], layout[0]["compose"] as? Bool == true,
                  Set(layout[1].keys) == ["material"], Set(authored[0].keys).isSubset(of: ["id"]),
                  let pass = try decode(layout[1], override: authored[1], prefix: prefix, resources: resources),
                  pass.material == "refract", pass.shader == "refract", Set(pass.values.keys) == ["scale", "strength"],
                  (2...3).contains(pass.textures.count), pass.textures[0] is NSNull,
                  let normal = pass.textures.last as? String
            else { return nil }
            var result = effect, parameters = pass.object
            if pass.textures.count == 2 { parameters["textures"] = [NSNull(), NSNull(), normal] }
            result["file"] = "effects/refraction/effect.json"
            result["passes"] = [Object(), parameters]
            return result
        }
        var passes = [Pass]()
        for (declaration, override) in zip(layout, authored) {
            guard let pass = try decode(declaration, override: override, prefix: prefix, resources: resources) else {
                return nil
            }
            passes.append(pass.localInput(layerID: layerID))
        }
        var result = effect
        if passes.count == 16 {
            guard let operatorPass = try pyramid(passes, layout: layout, targets: targets) else { return nil }
            result["file"] = "effects/pyramidbloom/effect.json"
            result["passes"] = [operatorPass]
            return result
        }
        if passes.count >= 5 && passes[1].shader == "coc" {
            guard let lens = try depthOfField(passes, layout: layout, targets: targets) else { return nil }
            result["file"] = "effects/depthoffield/effect.json"
            result["passes"] = [lens]
            return result
        }
        if passes.count == 4 || passes.count == 5 {
            guard let (name, normalized) = try composite(passes, layout: layout, targets: targets) else { return nil }
            result["file"] = "effects/\(name)/effect.json"
            result["passes"] = normalized
            return result
        }
        if passes.count == 2 {
            if passes.map(\.shader) == ["shadowmap", "crtscreen"] {
                guard let display = try crtScreen(passes, layout: layout, targets: targets) else { return nil }
                result["file"] = "effects/crtscreen/effect.json"
                result["passes"] = [display]
                return result
            }
            guard try isGaussian(passes, layout: layout, targets: targets) else { return nil }
            result["file"] = "effects/blur/effect.json"
            result["passes"] = passes.map(\.object)
            return result
        }
        let pass = passes[0]
        guard passes.count == 1, targets.isEmpty, Set(layout[0].keys) == ["material"], pass.material == pass.shader,
              let (name, values) = try stock(pass) else { return nil }
        result["file"] = "effects/\(name)/effect.json"
        var normalized = pass.object
        normalized["constantshadervalues"] = values
        result["passes"] = [normalized]
        return result
    }

    private static func decode(_ declaration: Object, override: Object, prefix: String,
                               resources: SceneResources) throws -> Pass? {
        let path = try declaration.text("material")
        let materialPrefix = "materials/" + prefix
        guard let material = stem(path, under: materialPrefix, suffix: ".json") else { return nil }
        let descriptor = try resources.json(path)
        let stages = try descriptor.objects("passes", limit: 8)
        guard stages.count == 1 else { return nil }
        let stage = stages[0]
        guard let shader = try stem(stage.text("shader"), under: prefix, suffix: ""),
              try stage.text("blending", default: "normal").lowercased() == "normal" else { return nil }
        try stage.rejectActive(["target", "bind", "command", "commands"])
        try override.rejectActive(["target", "bind", "command", "commands", "shader", "material"])
        func fields(_ key: String) throws -> Object {
            var result = Object()
            for raw in [stage, override] {
                guard let input = raw.present(key) else { continue }
                guard let data = input as? Object, data.count <= 64,
                      data.keys.allSatisfy({ $0.utf8.count <= 128 }) else {
                    throw SceneDrawingError.invalid("workshop effect parameters")
                }
                result.merge(data) { _, value in value }
            }
            return result
        }
        guard let textures = (override.present("textures") ?? stage.present("textures") ?? []) as? [Any],
              textures.count <= 8 else { throw SceneDrawingError.invalid("workshop effect textures") }
        return try Pass(material: material, shader: shader, values: fields("constantshadervalues"),
                        flags: fields("combos"), textures: textures)
    }

    private static func stem(_ path: String, under prefix: String, suffix: String) -> String? {
        let lower = path.lowercased()
        guard lower.hasPrefix(prefix), lower.hasSuffix(suffix) else { return nil }
        let stem = lower.dropFirst(prefix.count).dropLast(suffix.count)
        guard (1...64).contains(stem.utf8.count),
              stem.utf8.allSatisfy({ (97...122).contains($0) || $0 == 95 || $0 == 50 || $0 == 52 })
        else { return nil }
        let name = stem.replacingOccurrences(of: "_", with: "")
        switch name {
        case "blurdownsample4", "localcontrastdownsample4", "shinedownsample2", "godraysdownsample2":
            return String(name.dropLast())
        default: return name
        }
    }

    /// A separable blur either directly composes both passes or sends the
    /// horizontal result through one private intermediate. This renderer
    /// implements the pair as one Gaussian and never creates authored targets.
    private static func isGaussian(_ passes: [Pass], layout: [Object], targets: [Object]) throws -> Bool {
        guard passes.map(\.material) == ["blurprecisegaussianx", "blurprecisegaussiany"],
              passes.allSatisfy({ $0.shader == "blurprecisegaussian" && $0.textures.isEmpty &&
                  Set($0.values.keys) == ["scale"] && Set($0.flags.keys).isSubset(of: ["KERNEL","ENABLEMASK","VERTICAL"])
              }), try number(passes[0].flags["VERTICAL"], field: "horizontal axis", default: 0) == 0,
              try number(passes[1].flags["VERTICAL"], field: "vertical axis", default: 0) == 1 else { return false }
        if targets.isEmpty {
            return Set(layout[0].keys) == ["material", "compose"] && layout[0]["compose"] as? Bool == true &&
                Set(layout[1].keys) == ["material"]
        }
        guard targets.count == 1, Set(layout[0].keys) == ["material", "target"],
              Set(layout[1].keys) == ["material", "bind"],
              let key = targets[0]["name"] as? String, !key.isEmpty,
              layout[0]["target"] as? String == key else { return false }
        let entries = try layout[1].objects("bind", limit: 8)
        return entries.count == 2 && entries[0]["name"] as? String == key &&
            entries[0]["index"] as? Int == 0 && entries[1]["index"] as? Int == 1 &&
            entries[1]["name"] is String
    }

    /// Recognize the fixed downsample, horizontal, vertical, combine
    /// pipeline. Ray effects insert a cast stage after downsampling.
    /// The native operator consumes parameters only. It does not allocate
    /// or evaluate package-defined render targets or binding commands.
    private static func composite(_ passes: [Pass], layout: [Object], targets: [Object]) throws -> (String, [Object])? {
        guard targets.count == 2, let first = layout[0]["target"] as? String,
              let second = layout[1]["target"] as? String, first != second,
              !first.isEmpty, !second.isEmpty, Set(targets.compactMap { $0["name"] as? String }) == [first, second]
        else { return nil }
        let route = [first, second]
        let final = passes.count - 1
        var originalInput: String?
        for (i, stage) in layout.enumerated() {
            let last = i == final
            let required: Set<String> = last ? ["material", "bind"] : ["material", "bind", "target"]
            guard Set(stage.keys) == required, last || stage["target"] as? String == route[i % 2] else { return nil }
            let bindings = try stage.objects("bind", limit: 8)
            guard bindings.count == (last ? 2 : 1), bindings[0]["index"] as? Int == 0,
                  let source = bindings[0]["name"] as? String, !source.isEmpty,
                  i == 0 ? !route.contains(source) : source == route[(i - 1) % 2] else { return nil }
            if i == 0 { originalInput = source }
            if last {
                guard bindings[1]["index"] as? Int == (final == 3 ? 2 : 1),
                      let input = bindings[1]["name"] as? String, input == originalInput else { return nil }
            }
        }
        let names = passes.map(\.shader)
        let horizontal = final - 2, vertical = final - 1
        guard names[horizontal] == names[vertical],
              try number(passes[horizontal].flags["VERTICAL"], field: "horizontal axis", default: 0) == 0,
              try number(passes[vertical].flags["VERTICAL"], field: "vertical axis", default: 0) == 1 else { return nil }
        for (i, pass) in passes.enumerated() {
            let suffix = i == horizontal ? "x" : i == vertical ? "y" : ""
            guard pass.material == pass.shader + suffix else { return nil }
        }
        if passes.count == 5 {
            let kind = names[0] == "godraysdownsample" ? "godrays" : "shine"
            guard names == ["downsample", "cast", "gaussian", "gaussian", "combine"].map({ kind + $0 }),
                  passes[1].values["raylength"] != nil, passes[1].values["rayintensity"] != nil else { return nil }
            return (kind, passes.map(\.object))
        }
        guard passes[1].textures.isEmpty, passes[2].textures.isEmpty else { return nil }
        var textures = [Any]()
        var masks = [Any](repeating: NSNull(), count: 3)
        for pass in [passes[0], passes[final]] {
            for (slot, raw) in pass.textures.enumerated() {
                if raw is NSNull || raw as? String == "" { continue }
                guard slot == 1, let path = raw as? String, !path.lowercased().hasPrefix("_rt_") else { return nil }
                textures = [NSNull(), path]
                masks[pass.shader == "lightmap" ? 2 : 1] = path
            }
        }
        if names == ["lightmap", "blurgaussian", "blurgaussian", "apply"] {
            let source = passes[0].values, blur = passes[1].values, output = passes[3].values
            guard let threshold = source["Threshold"], let radius = blur["radius"],
                  let strength = output["strength"] else { return nil }
            let values: Object = ["radius": radius, "strength": strength, "threshold": threshold,
                                  "gamma": source["Gamma"] ?? 1, "damping": source["Damp brightness"] ?? 1,
                                  "opacity": output["Opacity"] ?? source["Opacity"] ?? 1,
                                  "tint": output["Tint"] ?? "1 1 1"]
            return ("lightbloom", [["constantshadervalues": values, "textures": masks]])
        }
        let kind = names[0] == "blurdownsample" ? "blur" : "localcontrast"
        guard names == ["downsample", "gaussian", "gaussian", "combine"].map({ kind + $0 }),
              let scale = passes[1].values["scale"], passes[2].values["scale"] != nil else { return nil }
        if try number(passes[3].flags["COMPOSITE"], field: "blur composite", default: 0) != 0 {
            guard kind == "blur", passes[3].values["compositecolor"] != nil else { return nil }
            var settings = passes[3].values
            settings["scale"] = scale
            return ("layeredblur", [["constantshadervalues": settings, "textures": textures,
                                      "combos": passes[3].flags]])
        }
        var normalized = passes.map(\.object)
        normalized[0]["textures"] = textures
        normalized[0]["constantshadervalues"] = passes[1].values
        return (kind, normalized)
    }

    private static func stock(_ pass: Pass) throws -> (String, Object)? {
        let keys = Set(pass.values.keys)
        var values = pass.values
        let kind = pass.shader
        switch kind {
        case "pixelate":
            guard keys == ["resolution_scale"], pass.textures.isEmpty, pass.flags.isEmpty else { return nil }
            return ("scaledpixels", values)
        case "depthmap":
            guard keys == ["1. strength/ distance", "2. midlevel", "3. normalize to center", "4. invert depth map"],
                  pass.textures.count == 2, pass.textures[0] is NSNull, pass.textures[1] is String,
                  pass.flags.isEmpty else { return nil }
            values["strength"] = values.removeValue(forKey: "1. strength/ distance")
            values["midlevel"] = values.removeValue(forKey: "2. midlevel")
            values["centered"] = values.removeValue(forKey: "3. normalize to center")
            values["invert"] = values.removeValue(forKey: "4. invert depth map")
        case "wavegfx":
            guard keys == ["Number of ribbons", "Twist period", "Wave period"],
                  pass.textures.isEmpty, pass.flags.isEmpty else { return nil }
        case "sinewave":
            guard keys.isSuperset(of: ["Amplitude", "Frequency", "Intensity", "Offset", "Speed",
                                       "Thickness", "Wave Color", "Wave Opacity"]),
                  pass.textures.allSatisfy({ $0 is NSNull || $0 as? String == "" }) else { return nil }
            values["color"] = values.removeValue(forKey: "Wave Color")
            values["opacity"] = values.removeValue(forKey: "Wave Opacity")
            values["wavethickness"] = values.removeValue(forKey: "Thickness")
        case "clippingmask":
            guard keys.isEmpty, pass.textures.isEmpty, pass.flags.isEmpty else { return nil }
        case "dotmatrixmobilefix":
            guard keys.isSuperset(of: ["Alpha", "Color", "Default Circle Size", "Map Influence", "Movement",
                                       "Noise Movement", "Rotate", "Scale", "Smoothing"]) else { return nil }
        case "fadeout":
            guard keys == ["Age in Seconds"], pass.textures.isEmpty else { return nil }
        case "audioresponsiveoscilloscope":
            guard keys.isSuperset(of: ["Audio exponent", "Color", "Wave smoothness", "Wave thickness",
                                        "Opacity", "Scope", "Scale", "Flow"]) else { return nil }
        case "audioline":
            guard let color = values["曲线颜色"], let thickness = values["曲线粗细"],
                  let amplitude = values["整体振幅"], let baseline = values["垂直位置"],
                  let range = values["频率范围 (0-63)"], let opacity = values["曲线透明度"],
                  let fill = values["区域颜色"], pass.textures.isEmpty else { return nil }
            values = ["color": color, "fillcolor": fill, "wavethickness": thickness, "scale": amplitude,
                      "offset": baseline, "frequencymax": range, "opacity": opacity,
                      "peaks": values["中心突出强度"] ?? 0, "peakpower": values["中心聚集度 (值越大越尖锐)"] ?? 1,
                      "wavesmoothness": values["曲线平滑度"] ?? 0, "audioexponent": values["对数强度"] ?? 1]
        case "video":
            // A single-pass radial audio light with no media samplers.
            guard keys == ["R", "Sound Strength", "color"], pass.textures.isEmpty,
                  let radius = values["R"], let amount = values["Sound Strength"], let color = values["color"]
            else { return nil }
            return ("spectralglow", ["radius": radius, "brightness": amount, "color": color])
        case "distortionglitch":
            guard keys.isSuperset(of: ["Bounce X", "Bounce Y", "Warp", "Fault 1 multiplier", "Fault 2 multiplier",
                                       "Noise opacity", "Noise speed", "Opacity"]) else { return nil }
        case "lensdistorsion":
            let shared: Set<String> = ["Chromatic aberration", "Distorsion 1", "Distorsion 2", "Focus length", "General", "Zoom"]
            if keys == shared.union(["Center"]) {
                guard Set(pass.flags.keys).isSubset(of: ["TYPE", "INVERT"]),
                      [0.0, 1.0].contains(try number(pass.flags["TYPE"], field: "lens type", default: 0)),
                      [0.0, 1.0].contains(try number(pass.flags["INVERT"], field: "lens inversion", default: 0)),
                      pass.textures.isEmpty || (pass.textures.count == 2 && pass.textures[0] is NSNull &&
                                               pass.textures[1] is String) else { return nil }
            } else {
                guard keys.subtracting(["ratio"]) == shared.union(["center", "size"]), pass.textures.isEmpty else {
                    return nil
                }
            }
        case "tonemapping":
            guard keys.isSuperset(of: ["Exposure adjustment", "White level adjustment", "Luminance saturation",
                                       "Shoulder strength", "Linear strength", "Linear angle", "Toe strength",
                                       "Toe numerator", "Toe denominator", "Opacity"]), pass.textures.isEmpty,
                  try number(pass.flags["TONEMAP"], field: "tone curve", default: 4) == 4 else { return nil }
        case "roundedmask":
            guard keys.isSuperset(of: ["Size", "Radius", "Softness"]), pass.textures.isEmpty else { return nil }
        case "framebuilder":
            guard keys.isSuperset(of: ["frameAlpha", "frameColor", "inColor", "insideAlpha", "outColor", "outAlpha",
                                       "Thickness", "Notch size", "ui_editor_properties_size"]),
                  pass.textures.isEmpty else { return nil }
        case "proceduralnoise":
            guard keys.isSuperset(of: ["Color high", "Color low", "Thresholds", "Magnitude", "Opacity",
                                       "Scale", "animationspeed"]),
                  pass.textures.count <= 4, pass.textures.enumerated().allSatisfy({ slot, item in
                      if item is NSNull || item as? String == "" { return true }
                      guard let path = item as? String else { return false }
                      // WorkshopFilter validates the layer reference in slot 3
                      // and samples the local coverage mask in slot 1.
                      return slot == 3 || (slot == 1 && !path.lowercased().hasPrefix("_rt_"))
                  })
            else { return nil }
            let fractals: Set<String> = ["Fractals", "Fractal influence", "Fractal scaling"]
            if keys.isDisjoint(with: fractals), keys.isSuperset(of: ["Gradient", "Exponent", "Offset", "Seed"]) {
                values["Fractals"] = 1
            } else if !keys.isSuperset(of: fractals) { return nil }
        case "crtscanline":
            guard keys.isSuperset(of: ["Noise Intensity", "Scan Line Intensity", "Scan Line Size",
                                        "Scan Line Speed", "Vignette Intensity"]),
                  pass.textures.allSatisfy({ $0 is NSNull || $0 as? String == "" }) else { return nil }
        case "shifthue":
            guard keys == ["Speed"] else { return nil }
        case "hueshift":
            guard !keys.isDisjoint(with: ["speed", "audiobounds", "audioamount"]) else { return nil }
        case "contrastbasedsharpness":
            guard keys.isSuperset(of: ["Contrast Smoothness", "Max Contrast", "Overall Effect Power",
                                       "Sharpness Strength", "Smoothness"]) else { return nil }
        case "testshader":
            guard keys == ["Brightness", "Color", "Fixed Size", "Max Freq Range", "Min Freq Range",
                           "Radius", "Suppression"], pass.textures.isEmpty else { return nil }
            return ("spectralglow", values)
        case "chromaticaberration":
            guard keys.isSuperset(of: ["Red Channel Offset", "Green Channel Offset", "Blue Channel Offset", "Alpha"])
            else { return nil }
            return ("channeloffset", values)
        case "edgedetection":
            guard keys.isSuperset(of: ["detectmultiply", "detectthreshold", "outlinecolor", "outlinecolorbg"])
            else { return nil }
        case "fisheye":
            guard keys == ["center", "distortion", "size"] else { return nil }
        case "transform":
            guard keys.isSuperset(of: ["offset", "scale", "angle"]) else { return nil }
        case "skew":
            guard keys == ["bottom", "left", "right", "top"] else { return nil }
        case "periodicshake":
            guard keys.isSuperset(of: ["period", "duration", "strength", "timescale", "bounds"]) else { return nil }
        case "irismovement":
            guard keys.isSuperset(of: ["cursorscale", "cursorscalelimit", "cursorscalemultiplier"]) else { return nil }
        case "fire":
            guard keys.isSuperset(of: ["alpha", "colorend", "colorstart", "threshold", "speed"]) else { return nil }
        case "blurradialgaussian":
            guard let center = values["center"], let scale = values["scale"] else { return nil }
            return ("radialblur", ["center": center, "radius": scale])
        case "":
            // Older localized exports replace every character of both
            // filenames with underscores. Match the complete bar layout.
            guard keys == ["ui_browse_properties_scheme_color", "ui_editor_properties_opacity",
                           "栏的上下限", "栏的条数", "栏的间距"],
                  Set(pass.flags.keys) == ["RESOLUTION"], pass.textures.isEmpty else { return nil }
            values["Bar Color"] = values.removeValue(forKey: "ui_browse_properties_scheme_color")
            values["Bar Bounds"] = values.removeValue(forKey: "栏的上下限")
            values["Bar Count"] = values.removeValue(forKey: "栏的条数")
            values["Bar Spacing"] = values.removeValue(forKey: "栏的间距")
            return ("audiobars", values)
        case "simpleaudiobars":
            guard keys.contains("Bar Color"), !keys.isDisjoint(with: ["Bar Bounds", "Lower/Upper Bar Bounds",
                                                                      "ui_editor_properties_opacity"]),
                  pass.textures.isEmpty else { return nil }
            return ("audiobars", values)
        case "lensflaresun":
            guard pass.textures.count <= 2, keys.isSuperset(of: ["Position offset", "Color", "Opacity",
                                                                  "Sun Scale", "Scale", "pointerspeed"]) else {
                return nil
            }
        case "blendgradient":
            guard (2...4).contains(pass.textures.count), pass.textures[1] is String,
                  keys.isSuperset(of: ["multiply", "gradientscale"]) else { return nil }
        case "gradientcolor":
            guard pass.textures.isEmpty, keys.isSuperset(of: ["Color 1", "Color 2", "Amount", "Opacity"]) else {
                return nil
            }
        case "cutoutvignette":
            guard pass.textures.isEmpty,
                  keys.isSuperset(of: ["Cutout Alpha", "Cutout Color", "Cutout Scale", "Cutout Offset"]) else {
                return nil
            }
        case "colorgrading":
            guard keys.isSuperset(of: ["Brightness", "Contrast", "Channel influence"]) ||
                  keys.isSuperset(of: ["Color temperature", "White balance tint"]) else { return nil }
        case "colorkey":
            guard keys.isSuperset(of: ["color", "tolerance", "fuzziness"]) else { return nil }
        case "blend":
            if pass.textures.isEmpty, keys.isSubset(of: ["blendangle", "blendoffset", "blendscale", "multiply"]),
               let mode = pass.flags["BLENDMODE"], [0, 9].contains(try number(mode, field: "blend mode", default: -1)) {
                return ("backgroundblend", values)
            }
            guard (2...3).contains(pass.textures.count), pass.textures[1] is String,
                  keys.isSubset(of: ["blendangle", "blendoffset", "blendscale", "multiply", "alpha"]) else { return nil }
        case "iris":
            guard keys.isSuperset(of: ["phase", "noiseamount", "speed", "rough"]) else { return nil }
        case "watercaustics":
            guard keys.isSuperset(of: ["Color", "Opacity", "Speed", "Scale", "Iterations"]) else { return nil }
            values["colorend"] = values.removeValue(forKey: "Color")
            values["alpha"] = values.removeValue(forKey: "Opacity")
        case "perspective":
            guard keys == ["bottom", "left", "right", "top"], values.values.allSatisfy({ $0 is NSNumber }) else {
                return nil
            }
            let top = try number(values["top"], field: "top", default: 0)
            let bottom = try number(values["bottom"], field: "bottom", default: 0)
            let left = try number(values["left"], field: "left", default: 0)
            let right = try number(values["right"], field: "right", default: 0)
            values = ["point0": [top, left], "point1": [1 - top, right],
                      "point2": [1 - bottom, 1 - right], "point3": [bottom, 1 - left]]
        case "opacity":
            guard keys.isSubset(of: ["alpha"]), !keys.isEmpty || pass.textures.count == 2 else { return nil }
        case "tint":
            guard keys.contains("color"), keys.isSubset(of: ["color", "alpha"]) else { return nil }
        case "shake":
            guard keys.isSuperset(of: ["strength", "bounds"]) else { return nil }
        case "scroll":
            guard keys.isSuperset(of: ["speedx", "speedy"]) ||
                  keys.isSuperset(of: ["ui_editor_properties_speed_x", "ui_editor_properties_speed_y"]) else { return nil }
        case "waterwaves":
            guard keys.isSuperset(of: ["speed", "scale", "strength", "direction"]) else { return nil }
        case "waterripple":
            guard keys.isSuperset(of: ["ripplestrength", "animationspeed", "ratio"]) else { return nil }
        case "waterflow":
            guard keys.isSuperset(of: ["phasescale", "strength", "speed"]) else { return nil }
        case "foliagesway":
            if keys == ["cornerweights", "directionweights", "phase", "power", "speed", "strength"] {
                return ("cornersway", values)
            }
            guard keys.isSuperset(of: ["phase", "strength", "speeduv", "scale"]) else { return nil }
        case "pulse":
            guard keys.isSuperset(of: ["tintlow", "tinthigh"]),
                  !keys.isDisjoint(with: ["amount", "audioamount"]) else { return nil }
        case "spin":
            guard keys.isSuperset(of: ["angle", "speed", "center", "size"]) else { return nil }
        case "vhs":
            guard keys.isSuperset(of: ["chromatic", "scale", "distortionstrength"]) else { return nil }
        case "sharpenfilter":
            guard keys == ["Radius", "Strength"], let radius = values["Radius"],
                  let strength = values["Strength"] else { return nil }
            return ("sharpen", ["radius": radius, "strength": strength])
        default: return nil
        }
        return (kind, values)
    }
}

private extension WorkshopEffect {
    private static func isMotionTrail(_ layout: [Object], _ authored: [Object], _ targets: [Object],
                                      _ prefix: String, _ resources: SceneResources) throws -> Bool {
        let transfer = layout[1]
        guard Set(layout[0].keys) == ["bind", "target", "material"], Set(layout[2].keys) == ["bind", "material"],
              Set(transfer.keys) == ["command", "source", "target"], transfer["command"] as? String == "copy",
              let current = transfer["source"] as? String, let previous = transfer["target"] as? String,
              !current.isEmpty, !previous.isEmpty, current != previous,
              Set(targets.compactMap({ $0["name"] as? String })) == [current, previous],
              layout[0]["target"] as? String == current, Set(authored[1].keys).isSubset(of: ["id"]) else { return false }
        let reads = try layout[0].objects("bind", limit: 2), writes = try layout[2].objects("bind", limit: 1)
        guard reads.count == 2, writes.count == 1, reads[0]["index"] as? Int == 0,
              let source = reads[0]["name"] as? String, !source.isEmpty, source != current, source != previous,
              reads[1]["index"] as? Int == 1, reads[1]["name"] as? String == previous,
              writes[0]["index"] as? Int == 0, writes[0]["name"] as? String == current else { return false }
        guard let first = try decode(layout[0], override: authored[0], prefix: prefix, resources: resources),
              let last = try decode(layout[2], override: authored[1], prefix: prefix, resources: resources),
              first.shader == "motionbluraccumulation", first.material == first.shader,
              last.shader == "motionblurcombine", last.material == last.shader,
              first.flags.isEmpty, Set(first.values.keys) == ["rate"], first.textures.count <= 3,
              last.flags.isEmpty, last.values.isEmpty, last.textures.isEmpty else { return false }
        return true
    }

    private static func crtScreen(_ passes: [Pass], layout: [Object], targets: [Object]) throws -> Object? {
        guard targets.count == 1, let target = targets[0]["name"] as? String, !target.isEmpty,
              Set(layout[0].keys) == ["material", "target", "bind"], layout[0]["target"] as? String == target,
              Set(layout[1].keys) == ["material", "bind"],
              passes.allSatisfy({ $0.material == $0.shader && $0.textures.isEmpty }) else { return nil }
        let first = try layout[0].objects("bind", limit: 2), second = try layout[1].objects("bind", limit: 2)
        guard first.count == 1, second.count == 2, let input = first[0]["name"] as? String,
              input != target, !input.isEmpty, first[0]["index"] as? Int == 0, second[0]["index"] as? Int == 0,
              second[0]["name"] as? String == target, second[1]["index"] as? Int == 1,
              second[1]["name"] as? String == input, let grain = passes[0].values["Static noise"],
              let vignette = passes[0].values["Vignette"], let resolution = passes[0].values["Resolution"],
              Set(passes[1].values.keys).isSuperset(of: ["Brightness", "Scan line count", "Saturation", "Light bleed"])
        else { return nil }
        var settings = passes[1].values
        settings["Noise intensity"] = grain
        settings["Vignette intensity"] = vignette
        settings["Resolution"] = resolution
        settings["Mask opacity"] = passes[0].values["Opacity"] ?? 1
        return ["constantshadervalues": settings, "combos": passes[1].flags]
    }

    /// Collapse recognized circle-of-confusion pipelines to a bounded native
    /// lens blur. Negative indices below denote the original source image.
    private static func depthOfField(_ passes: [Pass], layout: [Object], targets: [Object]) throws -> Object? {
        let extended = passes.count == 7
        let materials = extended
            ? ["downsample", "coc", "gaussianprecisex", "gaussianprecisey", "bokeh", "gaussianx", "gaussiany"]
            : ["downsample", "coc", "bokehblur", "gaussianx", "gaussiany"]
        let shaders = extended
            ? ["downsample", "coc", "gaussian", "gaussian", "bokeh", "gaussian", "gaussian"]
            : ["downsample", "coc", "bokehblur", "gaussian", "gaussian"]
        let targetCount = extended ? 5 : 3
        guard passes.map(\.material) == materials, passes.map(\.shader) == shaders, targets.count == targetCount,
              passes.enumerated().allSatisfy({ $0.offset == 1 || $0.element.textures.isEmpty }),
              passes[1].textures.count <= 3 else { return nil }
        let route: [[(Int, Int)]] = extended
            ? [[(0,-1)], [(0,0)], [(0,-1),(2,1)], [(0,2),(1,-1),(2,1)], [(0,0),(1,1)],
               [(0,4),(2,1)], [(0,0),(1,3),(2,1)]]
            : [[(0,-1)], [(0,-1)], [(0,0),(1,1)], [(0,2),(2,1)], [(0,0),(1,-1),(2,1)]]
        let names = layout.prefix(targetCount).compactMap { $0["target"] as? String }
        guard Set(names).count == targetCount, !names.contains(""),
              Set(names) == Set(targets.compactMap({ $0["name"] as? String })) else { return nil }
        for (i, stage) in layout.enumerated() {
            let last = i == layout.count - 1
            let required: Set<String> = last ? ["material", "bind"] : ["material", "bind", "target"]
            guard Set(stage.keys) == required, last || stage["target"] as? String == names[i % targetCount] else {
                return nil
            }
            let bindings = try stage.objects("bind", limit: 3)
            guard bindings.count == route[i].count else { return nil }
            for (binding, (slot, source)) in zip(bindings, route[i]) {
                guard binding["index"] as? Int == slot, let label = binding["name"] as? String,
                      source < 0 ? !names.contains(label) : label == names[source] else { return nil }
            }
        }
        let bokeh = passes[extended ? 4 : 2].values
        guard let final = passes.last, let aperture = bokeh[extended ? "Aperture" : "Strength"],
              let gamma = bokeh[extended ? "Gamma" : "Highlight factor (gamma)"],
              let opacity = final.values["Opacity"],
              try number(final.flags["VERTICAL"], field: "vertical axis", default: 0) == 1 else { return nil }
        let values: Object = ["Aperture": aperture, "Gamma": gamma, "Opacity": opacity,
                              "Highlights": bokeh["Highlights"] ?? 1]
        // The longer route has an extra pair of full-resolution Gaussian
        // passes feeding the final composite. Preserve that distinction
        // when collapsing the graph to one bounded lens operation.
        return ["constantshadervalues": values, "textures": passes[1].textures,
                "combos": ["PRECISE": extended ? 1 : 0]]
    }
}

private extension WorkshopEffect {
    /// Four levels with one horizontal and one vertical pass apiece. Check
    /// every route against the expected alternation before reducing the graph
    /// to one native operator. No authored framebuffer allocations occur.
    private static func pyramid(_ passes: [Pass], layout: [Object], targets: [Object]) throws -> Object? {
        guard targets.count == 8, passes.count == 16, passes.allSatisfy({ $0.textures.isEmpty }) else { return nil }
        let names = targets.compactMap { $0["name"] as? String }
        guard Set(names).count == 8, !names.contains("") else { return nil }
        let stages = ["lightmap", "blurgaussian", "blurgaussian",
                      "downsample", "blurgaussian", "blurgaussian",
                      "downsample", "blurgaussian", "blurgaussian",
                      "downsample", "blurgaussian", "blurgaussian",
                      "upsample", "upsample", "upsample", "apply"]
        let writes = [0,1,0,2,3,2,4,5,4,6,7,6,4,2,0]
        var originalInput: String?
        for (index, stage) in layout.enumerated() {
            let pass = passes[index]
            let last = index == 15
            let fields: Set<String> = last ? ["bind", "material"] : ["bind", "material", "target"]
            guard Set(stage.keys) == fields, pass.shader == stages[index],
                  last || stage["target"] as? String == names[writes[index]] else { return nil }
            if pass.shader == "blurgaussian" {
                let vertical = index % 3 == 2
                guard pass.material == pass.shader + (vertical ? "y" : "x"),
                      try number(pass.flags["VERTICAL"], field: "axis", default: 0) == (vertical ? 1 : 0),
                      pass.values["radius"] != nil else { return nil }
            } else if pass.material != pass.shader { return nil }
            let links = try stage.objects("bind", limit: 2)
            guard links.count == (last ? 2 : 1), links[0]["index"] as? Int == 0,
                  let input = links[0]["name"] as? String, !input.isEmpty,
                  index == 0 ? !names.contains(input) : input == names[writes[index - 1]] else { return nil }
            if index == 0 { originalInput = input }
            if last {
                guard links[1]["index"] as? Int == 2, let base = links[1]["name"] as? String,
                      base == originalInput else { return nil }
            }
        }
        var settings = passes[0].values
        guard Set(settings.keys).isSuperset(of: ["gamma", "opacity", "radius", "strength", "threshold"]),
              let tint = passes[15].values["Tint"] else { return nil }
        settings["tint"] = tint
        return ["constantshadervalues": settings]
    }
}
