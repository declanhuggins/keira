// SPDX-License-Identifier: MIT

/// The stock overlay has one incoming image and one optional painted mask.
/// Use a fixed displacement field. No shader or pass graph is loaded.
enum WaterOverlay {
    static func validate(_ passes: [Object]) throws {
        guard passes.count <= 1 else { throw SceneDrawingError.invalid("water overlay passes") }
        guard let pass = passes.first else { return }
        guard Set(pass.keys).isSubset(of: ["id", "combos", "constantshadervalues", "textures"]),
              let combos = (pass["combos"] ?? Object()) as? Object,
              Set(combos.keys).isSubset(of: ["MASK"]),
              let controls = (pass["constantshadervalues"] ?? Object()) as? Object,
              Set(controls.keys).isSubset(of: ["animationspeed", "scale", "strength"]),
              let textures = (pass["textures"] ?? []) as? [Any], textures.count <= 2 else {
            throw SceneDrawingError.unsupported("water overlay layout")
        }
        let masked = textures.count == 2 && !((textures[1] as? String) ?? "").isEmpty
        let expected = masked ? 1.0 : 0.0
        guard try number(combos["MASK"], field: "overlay mask", default: expected) == expected else {
            throw SceneDrawingError.invalid("water overlay mask")
        }
    }

    static func prepare(_ values: inout [SIMD4<Float>], time: Double) {
        let speed = Double(min(2, max(0, values[1].x)))
        // All phase rates are multiples of 1/10. Keep trigonometry in a
        // small range during long playback, including deterministic seeks.
        values[1].x = Float((time * speed).truncatingRemainder(dividingBy: 20 * .pi))
        values[2].x = min(1, max(0, values[2].x))
        values[3].x = min(2, max(0.1, values[3].x))
    }

    // Spatial frequencies and amplitudes estimated from coordinate ramps
    // at several scales. Phase velocities approximate traveling water.
    static let source = """
    float2 overlayWaves(float2 uv, float2 aspect, float scale, float strength, float phase) {
        // Work in units of layer height, with the origin at the top left.
        float2 p = float2(uv.x / aspect.x, 1 - uv.y) * (6.2831853f * scale);
        float2 swell = sin(p.yx * float2(1,1.1) + phase * float2(1,-1.2));
        float2 fine = sin(p.yx * float2(2.3,2.7) + phase * float2(-1.7,1.9));
        float2 drift = sin(p * float2(1.7,1.9) + phase * float2(1.3,-0.9));
        float2 field = swell + mix(drift,fine,float2(0.56,0.52));
        // Fade the normal component independently on each axis, allowing
        // tangential flow along a border without pulling texels outside it.
        float2 distance = min(uv,1-uv) / aspect;
        float2 fade = smoothstep(float2(0),float2(max(0.00001f,0.08f * strength)),distance);
        return field * fade * aspect * float2(0.02,-0.02) * strength;
    }
    """
}
