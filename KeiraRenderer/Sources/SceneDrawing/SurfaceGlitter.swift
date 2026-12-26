// SPDX-License-Identifier: MIT

import Foundation

/// The prepare stage owns a noise map. The combine stage owns the painted
/// mask. Collapse the private repeating tile into a fixed procedural lookup,
/// without constructing any framebuffers or accepting sampler redirects.
enum SurfaceGlitter {
    static func layout(_ passes: [Object]) throws -> Object {
        guard passes.count == 2 else { throw SceneDrawingError.invalid("glitter passes") }
        var values = Object(), flags = Object()
        var slots: [Any] = [NSNull(), NSNull(), NSNull()]
        for (stage, pass) in passes.enumerated() {
            let controls: Set<String> = stage == 0 ? ["density", "speed"] : ["scale", "alpha", "color", "glittercolor"]
            let options: Set<String> = stage == 0 ? [] : ["BLENDMODE", "MASK"]
            guard Set(pass.keys).isSubset(of: ["id", "combos", "constantshadervalues", "textures"]),
                  let fields = (pass.present("constantshadervalues") ?? Object()) as? Object,
                  Set(fields.keys).isSubset(of: controls),
                  let combos = (pass.present("combos") ?? Object()) as? Object,
                  Set(combos.keys).isSubset(of: options),
                  let textures = (pass.present("textures") ?? []) as? [Any], textures.count <= stage + 2 else {
                throw SceneDrawingError.unsupported("glitter layout")
            }
            for (slot, item) in textures.enumerated() {
                if item is NSNull || item as? String == "" { continue }
                guard slot == stage + 1, let path = item as? String, !path.lowercased().hasPrefix("_rt_") else {
                    throw SceneDrawingError.unsupported("glitter sampler")
                }
                slots[2 - stage] = path
            }
            values.merge(fields) { _, new in new }
            flags.merge(combos) { _, new in new }
        }
        if values["color"] == nil { values["color"] = values["glittercolor"] }
        return ["constantshadervalues": values, "combos": flags, "textures": slots]
    }

    static let source = """
    float3 glitterLight(float2 uv, float2 extent, float3 color, texture2d<float> noise,
                        constant float4 *u) {
        constexpr sampler tile(coord::normalized, address::repeat, filter::nearest);
        float scale = clamp(u[3].x, 0.1f, 5.0f);
        float density = saturate(u[2].x);
        float intensity = clamp(u[4].x, 0.0f, 5.0f) * u[0].z;
        if (density == 0 || intensity <= 0) return color;

        // A stable address controls occupancy, so changing density only
        // adds or removes lights. Speed changes the duration of a flash.
        float2 position = float2(uv.x * extent.x / extent.y, 1 - uv.y) * (256 * scale);
        float2 cell = floor(position);
        float2 key = (cell + 0.5f) / 256;
        float seed = (int(u[0].w) & 2) ? noise.sample(tile, float2(key.x, -key.y)).r : 0;
        float2 address = floor(fract(key) * 256) + floor(seed * 255);
        if (grain(address) >= density) return color;
        float age = fract(grain(address + 77) + u[0].y * clamp(u[1].x, 0.0f, 2.0f));
        float flash = 1 - smoothstep(0.0f, 0.09f, abs(age - 0.5f));
        if (flash == 0) return color;

        // Integrate small circular highlights over a pixel footprint to
        // avoid full-bright single-pixel flashes on reduced surfaces.
        float footprint = scale * 256 / extent.y;
        float radius = max(0.38f, 0.5f * footprint);
        float spot = 1 - smoothstep(0.0f, radius, length(fract(position) - 0.5f));
        float coverage = flash * spot * min(1.0f, 0.58f / (radius * radius));
        float3 light = u[5].rgb * intensity;
        return mix(color, blendRGB(color, light, int(clamp(u[6].x, 0.0f, 32.0f))), coverage);
    }
    """
}
