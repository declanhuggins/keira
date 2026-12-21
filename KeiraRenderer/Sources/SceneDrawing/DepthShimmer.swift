// SPDX-License-Identifier: MIT

/// A traveling band in depth space. Sample the supplied depth image once
/// per pixel, regardless of how many bands are visible.
enum DepthShimmer {
    static func validate(_ passes: [Object], bindings: Bindings) throws -> Float {
        guard passes.count == 1, let pass = passes.first,
              Set(pass.keys).isSubset(of: ["id", "textures", "constantshadervalues", "combos"]),
              let slots = pass["textures"] as? [Any], (2...3).contains(slots.count),
              let depth = slots[1] as? String, !depth.isEmpty,
              let controls = (pass.present("constantshadervalues") ?? Object()) as? Object,
              Set(controls.keys).isSubset(of: ["brightness", "color", "delay", "depthend", "depthstart",
                                               "fadebottom", "fadesides", "fadetop", "granularity", "speed", "width"]),
              let flags = (pass.present("combos") ?? Object()) as? Object,
              Set(flags.keys).isSubset(of: ["BLENDMODE", "OPACITYMASK"]) else {
            throw SceneDrawingError.unsupported("depth shimmer layout")
        }
        let hasMask = slots.count == 3 && (slots[2] as? String)?.isEmpty == false
        let expected = hasMask ? 1.0 : 0.0
        guard try bindings.scalar(flags, "OPACITYMASK", expected) == expected,
              let mode = Int(exactly: try bindings.scalar(flags, "BLENDMODE", 32)), (0...32).contains(mode) else {
            throw SceneDrawingError.invalid("depth shimmer options")
        }
        return Float(mode)
    }

    static func prepare(_ u: inout [SIMD4<Float>], time: Double, blend: Float) {
        let speed = Double(min(32, max(-32, u[1].x)))
        let delay = Double(min(3600, max(0, u[6].x)))
        let phase = (time * abs(speed)).truncatingRemainder(dividingBy: 1 + abs(speed) * delay)
        // A negative speed reverses the sweep, but not the rest interval.
        u[1].x = phase > 1 ? -1 : Float(speed < 0 ? 1 - phase : phase)
        u[1].y = blend
    }

    static let source = """
    float shimmerEdge(float distance, float width) {
        return width > 0 ? smoothstep(0.0f, min(width,1.0f), distance) : 1.0f;
    }

    float4 depthShimmer(float4 base, float depth, float2 uv, constant float4 *u) {
        float start = saturate(u[7].x), span = saturate(u[8].x) - start;
        float phase = u[1].x, width = saturate(u[5].x);
        if (phase < 0 || abs(span) < 1e-6f || base.a <= 0 || width <= 0) return base;
        float along = (depth - start) / span;
        if (along < 0 || along > 1) return base;
        float waves = clamp(u[4].x, 1.0f, 128.0f);
        float delta = along * waves - phase;
        float nearest = clamp(round(delta), 0.0f, ceil(waves) - 1.0f);
        float glow = 1 - smoothstep(0.0f, width, abs(delta - nearest));
        glow *= shimmerEdge(min(uv.x, 1 - uv.x), u[9].x)
              * shimmerEdge(1 - uv.y, u[10].x) * shimmerEdge(uv.y, u[11].x);
        float power = clamp(u[2].x, 0.0f, 32.0f);
        float3 color = clamp(u[3].rgb, 0.0f, 32.0f) * max(power, 1.0f);
        float3 lit = blendRGB(base.rgb / max(base.a, 1e-6f), color, int(u[1].y));
        return float4(mix(base.rgb, lit * base.a, glow * saturate(power)), base.a);
    }
    """
}
