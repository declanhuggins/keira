// SPDX-License-Identifier: MIT

import Foundation

/// A small collection of declarative image material layouts. Match the
/// complete pass contract before resolving textures. No source, includes
/// or project-supplied function names participate in these operations.
enum FragmentImageMaterial {
    static func resolve(_ shader: String, passes: [Object], resources: SceneResources,
                        bindings: Bindings) throws -> Material? {
        if shader == "flowimage" || shader == "swayimage" ||
            (shader == "genericimage" && (passes.first?["constantshadervalues"] as? Object)?.keys.contains {
                ["bright", "power", "scroll 1 x", "scroll 1 y"].contains($0.lowercased())
            } == true) {
            return try motion(shader, passes: passes, resources: resources, bindings: bindings)
        }
        let parts = shader.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.first == "workshop", parts.last == "tint" || parts.last == "custom_tint" else { return nil }
        let scrolling = parts.last == "custom_tint"
        guard parts.count == 3, (1...20).contains(parts[1].utf8.count),
              parts[1].utf8.allSatisfy({ (48...57).contains($0) }), passes.count == 1,
              let pass = passes.first, try pass.text("shader").lowercased() == shader else {
            throw SceneDrawingError.unsupported("tint material family")
        }
        let fields: Set<String> = ["shader", "textures", "combos", "constantshadervalues", "blending",
                                   "cullmode", "depthtest", "depthwrite", "alphawriting"]
        guard fields.isSuperset(of: pass.keys),
              try pass.text("blending").lowercased() == "translucent",
              try pass.text("alphawriting", default: "default").lowercased() == "default",
              try pass.text("cullmode", default: "nocull").lowercased() == "nocull",
              try pass.text("depthtest", default: "disabled").lowercased() == "disabled",
              try pass.text("depthwrite", default: "disabled").lowercased() == "disabled",
              let flags = (pass.present("combos") ?? Object()) as? Object,
              let paths = pass["textures"] as? [String], paths.count == 1,
              let path = paths.first, path.lowercased().hasPrefix("workshop/\(parts[1])/"),
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }),
              let parameters = pass["constantshadervalues"] as? Object, parameters.count <= 16 else {
            throw SceneDrawingError.unsupported("tint material layout")
        }
        if scrolling {
            let required: Set<String> = ["Bright", "Power", "Scroll 1 X", "Scroll 1 Y", "color"]
            guard flags.isEmpty, required.isSubset(of: parameters.keys),
                  required.union(["Alpha"]).isSuperset(of: parameters.keys), neutralPower(parameters["Power"]) else {
                throw SceneDrawingError.unsupported("scrolling tint controls")
            }
            let settings: Object = ["sx": parameters["Scroll 1 X"] ?? 0, "sy": parameters["Scroll 1 Y"] ?? 0,
                                    "color": parameters["color"] ?? "1 1 1", "bright": parameters["Bright"] ?? 1,
                                    "alpha": parameters["Alpha"] ?? 1]
            let plan = try FragmentPlan(scrollTint, parameters: settings, bindings: bindings)
            var material = try Material(texture: resources.image(path))
            material.programs = [try MaterialStep(fixed: plan, textures: [:], dataSlot: nil, resources: resources)]
            return material
        }
        guard flags.count == 1, let version = flags.keys.first, version.lowercased() == "version",
              try bindings.scalar(flags, version) == 2 else {
            throw SceneDrawingError.unsupported("tint material version")
        }
        var controls = Object()
        for (key, raw) in parameters {
            let name = key.lowercased()
            // The v2 tint also serializes a neutral exponent. No nonlinear
            // or dynamically changing power is supported by this material.
            if key == "Power", neutralPower(raw) { continue }
            if name == "color" || name == "alpha" {
                guard controls.updateValue(raw, forKey: name) == nil else {
                    throw SceneDrawingError.invalid("duplicate tint control")
                }
                continue
            }
            // Some editor versions write zero-valued UI captions alongside
            // the actual controls. An identifier or an active value is not
            // a caption and needs a separate implementation.
            let identifier = key.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
            }
            guard !identifier, key.utf8.count <= 128, (raw as? NSNumber)?.doubleValue == 0 else {
                throw SceneDrawingError.unsupported("tint material control")
            }
        }
        guard controls.count == 2 else { throw SceneDrawingError.invalid("missing tint control") }
        let color = try bindings.vector(controls, "color", .white)
        let alpha = try bindings.scalar(controls, "alpha", 1)
        return try Material(texture: resources.image(path), tint: color, alpha: alpha)
    }

    private static func neutralPower(_ value: Any?) -> Bool {
        guard let power = value as? NSNumber, CFGetTypeID(power) != CFBooleanGetTypeID() else { return false }
        return power.doubleValue == 1
    }
}

private extension FragmentImageMaterial {
    /// The only arithmetic in these variants is authored here. Material
    /// metadata can supply sampler paths and bounded numeric operands.
    static func motion(_ shader: String, passes: [Object], resources: SceneResources,
                       bindings: Bindings) throws -> Material {
        guard passes.count == 1, let pass = passes.first,
              let raw = pass["constantshadervalues"] as? Object, raw.count <= 12,
              let paths = pass["textures"] as? [String],
              paths.allSatisfy({ !$0.isEmpty && !$0.lowercased().hasPrefix("_rt_") }) else {
            throw SceneDrawingError.unsupported("image motion layout")
        }
        try pass.rejectActive(["combos", "target", "vertexshader", "bind", "command", "usershadervalues"])
        var settings = Object()
        for (key, rawValue) in raw {
            guard settings.updateValue(rawValue, forKey: key.lowercased()) == nil else {
                throw SceneDrawingError.invalid("duplicate image control")
            }
        }
        var allowed: Set<String> = ["alpha", "bright", "power", "scroll 1 x", "scroll 1 y"]
        var slots = paths
        let source: String
        switch (shader, paths.count) {
        case ("genericimage", 1):
            source = scroll
        case ("swayimage", 2), ("flowimage", 2):
            allowed.formUnion(["speed", "amount"])
            source = shader == "swayimage" ? sway : flow
        case ("flowimage", 4):
            allowed = ["alpha", "bright", "power", "amount", "speed", "speed0", "speed1", "speed2"]
            // The three independent rates supersede the shared first rate.
            guard try bindings.scalar(settings, "speed") == bindings.scalar(settings, "speed0") else {
                throw SceneDrawingError.unsupported("layered flow rate")
            }
            slots.swapAt(0, 1)
            source = layeredFlow
        default: throw SceneDrawingError.unsupported("image motion texture count")
        }
        guard allowed.isSuperset(of: settings.keys), try bindings.scalar(settings, "power", 1) == 1 else {
            throw SceneDrawingError.unsupported("image motion controls")
        }
        settings["sx"] = settings["scroll 1 x"] ?? 0
        settings["sy"] = settings["scroll 1 y"] ?? 0
        let plan = try FragmentPlan(source, parameters: settings, bindings: bindings)
        var inputs = [Int: Texture]()
        for i in slots.indices.dropFirst() { inputs[i] = try resources.image(slots[i]) }
        var result = try Material(texture: resources.image(slots[0]), blend: Blend(pass.text("blending", default: "normal")),
                                  alpha: bindings.scalar(settings, "alpha", 1), brightness: bindings.scalar(settings, "bright", 1))
        result.programs = [try MaterialStep(fixed: plan, textures: inputs, dataSlot: inputs[1] == nil ? nil : 1,
                                            resources: resources)]
        return result
    }

    static let scroll = """
        uniform float sx; uniform float sy;
        void main() {
            vec2 uv = fract(v_TexCoord + vec2(sx, sy) * g_Time);
            gl_FragColor = texture2D(g_Texture0, uv);
        }
        """
    static let scrollTint = """
        uniform float sx; uniform float sy; uniform vec3 color; uniform float bright; uniform float alpha;
        void main() {
            vec2 uv = fract(v_TexCoord + vec2(sx, sy) * g_Time);
            gl_FragColor = texture2D(g_Texture0, uv) * vec4(color * bright, alpha);
        }
        """
    static let sway = """
        uniform float sx; uniform float sy; uniform float speed; uniform float amount;
        void main() {
            vec2 uv = v_TexCoord;
            float weight = texture2D(g_Texture1, fract(uv + vec2(sx, sy) * g_Time)).r;
            float drift = sin((uv.y + speed * g_Time) * 6.2831853) * weight * amount * 0.05;
            gl_FragColor = texture2D(g_Texture0, uv + vec2(drift, 0.0));
        }
        """
    static let flow = """
        uniform float sx; uniform float sy; uniform float speed; uniform float amount;
        void main() {
            vec2 uv = v_TexCoord;
            vec2 direction = (texture2D(g_Texture1, uv).rg * 2.0 - 1.0) * amount;
            vec2 base = uv + vec2(sx, sy) * g_Time;
            float clock = g_Time * speed;
            float a = fract(clock + 0.5) - 0.5;
            float b = fract(clock) - 0.5;
            vec4 front = texture2D(g_Texture0, fract(base - direction * a));
            vec4 back = texture2D(g_Texture0, fract(base - direction * b));
            gl_FragColor = mix(front, back, abs(a) * 2.0);
        }
        """
    static let layeredFlow = """
        uniform float speed0; uniform float speed1; uniform float speed2; uniform float amount;
        void main() {
            vec2 uv = v_TexCoord;
            vec2 flow = (texture2D(g_Texture1, uv).rg * 2.0 - 1.0) * amount * g_Time;
            vec4 a = texture2D(g_Texture0, fract(uv - flow * speed0));
            vec4 b = texture2D(g_Texture2, fract(uv - flow * speed1));
            vec4 c = texture2D(g_Texture3, fract(uv - flow * speed2));
            gl_FragColor = (a + b + c) / 3.0;
        }
        """
}
