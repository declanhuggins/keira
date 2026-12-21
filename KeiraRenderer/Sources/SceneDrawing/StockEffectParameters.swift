// SPDX-License-Identifier: MIT
import Foundation

/// Some stock exports store editor labels in place of the uniform names.
/// Resolve only known controls before choosing a renderer or matching a pass
/// layout. Keep each binding intact, including its animation or user setting.
enum StockEffectParameters {
    private static let controls: [String: Set<String>] = [
        "blendgradient": ["edgebrightness", "edgecolor", "gradientscale", "multiply"],
        "blur": ["scale", "compositealpha", "compositecolor", "compositeoffset"],
        "blurprecise": ["scale"],
        "blurradial": ["center", "scale"],
        "chromaticaberration": ["center", "centerfalloff", "direction", "strength"],
        "cursorripple": ["rippledecay", "ripplescale", "ripplespeed", "ripplestrength"],
        "edgedetection": ["alpha", "outlinecolor", "outlinecolorbg", "detectmultiply", "detectthreshold", "size"],
        "fisheye": ["center", "distortion", "size"],
        "godrays": ["blurscale", "rayintensity", "raylength", "raythreshold"],
        "lightshafts": ["colorastart", "colorend", "colorwexponent", "colorwintensity"],
        "localcontrast": ["scale", "strength"],
        "motionblur": ["rate"],
        "opacity": ["alpha", "opacity"],
        "pulse": ["noiseamount", "power", "speed", "tinthigh", "tintlow"],
        "scroll": ["speedx", "speedy"],
        "shine": ["blurscale", "rayintensity", "raylength", "raythreshold"],
        "spin": ["center", "speed", "size", "ratio"],
        "tint": ["color", "strength", "alpha"],
        "waterripple": ["ripplestrength", "ripplescale", "scrolldirection", "scrollspeed"]
    ]

    private static func field(_ key: String, effect: String) -> String {
        let prefix = "ui_editor_properties_"
        let lower = key.lowercased()
        let compact = lower.dropFirst(lower.hasPrefix(prefix) ? prefix.count : 0)
            .filter { $0 != " " && $0 != "_" }
        switch (effect, compact) {
        case ("edgedetection", "detectionmultiply"): return "detectmultiply"
        case ("edgedetection", "detectionthreshold"): return "detectthreshold"
        case ("edgedetection", "detectionsize"): return "size"
        case ("edgedetection", "outlinebackground"): return "outlinecolorbg"
        case ("lightshafts", "colorstart"): return "colorastart"
        case ("motionblur", "accumulationrate"): return "rate"
        case ("pulse", "pulsespeed"): return "speed"
        default: return compact
        }
    }

    static func resolve(_ effect: Object, path: String) throws -> Object {
        let parts = path.lowercased().split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "effects", parts[2] == "effect.json" else { return effect }
        let name = String(parts[1])
        guard let allowed = controls[name] else { return effect }
        var passes = try effect.objects("passes", limit: 16)
        var changed = false
        for i in passes.indices {
            guard let values = passes[i]["constantshadervalues"] as? Object else { continue }
            var resolved = values
            for (key, value) in values where key.utf8.count <= 128 && !allowed.contains(key) {
                let canonical = field(key, effect: name)
                guard allowed.contains(canonical) else { continue }
                // Existing canonical controls take precedence over editor
                // labels. Two labels alone must never depend on map order.
                if values[canonical] == nil, resolved.updateValue(value, forKey: canonical) != nil {
                    throw SceneDrawingError.invalid("duplicate effect parameter \(canonical)")
                }
                resolved.removeValue(forKey: key)
            }
            if resolved.keys != values.keys {
                passes[i]["constantshadervalues"] = resolved
                changed = true
            }
        }
        guard changed else { return effect }
        var output = effect
        output["passes"] = passes
        return output
    }
}
