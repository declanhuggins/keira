// SPDX-License-Identifier: MIT
import Foundation

/// Exact digests of the two authored stages with a NUL separator.
/// Paths and wallpaper strings are never interpolated into Metal source.
enum SynthShaders {
    static let layouts: [String: Int] = [
        "72951d8599853df372dfb04f8b3f9d348a3e62420928791d1dbfc12e1a4d59c0": 40, // Pattern field
        "95eaf763b81695e22648272de5323378310f701bf14f0c067d211bf3f77f084c": 41, // Hue-masked decal
        "8013562beb0a873eb1c024dc1ac8a3421a950dc27eb8c9147c3b59f7a1660a13": 42, // Cloud horizon
        "0f77d2c60bee3988498698dc9a595746001b33c3b2cce55752c952f640edab06": 43, // Displaced lattice
        "78e7065f85bc38d96f5e68a40ccee330e13266b7166af41617c99804be4745cf": 44, // Striped disc
    ]

    static func controls(id: Int, pass: Object, bindings: Bindings) throws -> [Track] {
        let slots = [40: 4, 41: 2, 42: 2, 43: 1, 44: 1]
        guard let count = slots[id], let names = pass["textures"] as? [String],
              names.count == count, names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }),
              let flags = (pass.present("combos") ?? Object()) as? Object,
              flags.isEmpty || (id == 41 && flags.count == 1 && flags.keys.first?.lowercased() == "dots"),
              pass.present("constantshadervalues") == nil || pass["constantshadervalues"] is Object else {
            throw SceneDrawingError.unsupported("synth material layout")
        }
        var parameters = Object()
        let settings = try MaterialStep.parameters(pass, bindings: bindings)
        guard settings.count <= 16 else { throw SceneDrawingError.budget("synth parameters") }
        for (key, value) in settings {
            guard key.utf8.count <= 256, parameters.updateValue(value, forKey: key.lowercased()) == nil else {
                throw SceneDrawingError.invalid("synth parameter")
            }
        }
        let supported: [Int: Set<String>] = [
            40: ["tint"], 41: ["tint"],
            42: ["clouds", "horizon", "ui_editor_properties_speed", "ui_editor_properties_scale"],
            43: ["gridnear", "gridfar", "gridbackground", "mountainscale", "shading"],
            44: ["colorsuntop", "colorsunbottom"]
        ]
        guard let allowed = supported[id], allowed.isSuperset(of: parameters.keys) else {
            throw SceneDrawingError.unsupported("synth parameter")
        }
        func color(_ key: String, _ r: Double, _ g: Double, _ b: Double) throws -> Track {
            try bindings.track(parameters, key, Vector(r, g, b, 1), count: 3)
        }
        switch id {
        case 40:
            return try [color("tint", 0.95, 0.85, 0.7)]
        case 41:
            let dots = try bindings.scalar(flags, flags.keys.first ?? "DOTS")
            guard dots == 0 || dots == 1 else { throw SceneDrawingError.invalid("dot variant") }
            return try [color("tint", 0.95, 0.05, 0.1), Track(Vector(repeating: dots))]
        case 42:
            return try [color("clouds", 0.05, 0.15, 0.4), color("horizon", 0.05, 0.15, 0.4),
                        bindings.track(parameters, "ui_editor_properties_speed", Vector(0.0007, -0.0011, 0, 0), count: 2),
                        bindings.track(parameters, "ui_editor_properties_scale", Vector(1.1, 1.1, 0.7, 0.7), count: 4)]
        case 43:
            return try [color("gridnear", 1, 0, 0.2), color("gridfar", 0, 0, 1),
                        color("gridbackground", 0.1, 0, 0.1), bindings.track(parameters, "mountainscale", .white),
                        bindings.track(parameters, "shading", .white)]
        case 44:
            return try [color("colorsuntop", 1, 0.85, 0.05), color("colorsunbottom", 1, 0, 0.35)]
        default: throw SceneDrawingError.unsupported("synth material")
        }
    }

    static let source = """
    // Convert editor coordinates to Core Image backing rows at texture boundaries.
    float2 synthUV(float2 p) { return float2(p.x, 1.0f - p.y); }

    // Each lattice vertex samples five noise bands. Never evaluate this
    // displacement per pixel or change the draw's validated vertex count.
    float synthHeight(float2 cell) {
        float amplitude = 0.5f, height = 0;
        for (uint octave = 0; octave < 5; ++octave) {
            float2 corner = floor(cell);
            float2 fade = smoothstep(float2(0), float2(1), fract(cell));
            float4 seeds = (corner.x + float4(0, 1, 0, 1)) * 12.9898f
                         + (corner.y + float4(0, 0, 1, 1)) * 4.1414f;
            // The terrain hash amplifies small errors in sine. Reduce in
            // single-precision half-turns, including after long playback.
            float4 h = fract(precise::sinpi(seeds * 0.3183098862f) * 43758.5453f);
            float2 rows = mix(h.xz, h.yw, fade.x);
            float noise = mix(rows.x, rows.y, fade.y);
            height += noise * noise * amplitude;
            // The editor's row-major matrix rotates the column vector by
            // -0.5 radians before doubling the octave frequency.
            cell = 100.0f + 1.7551651f * cell + 0.9588511f * float2(cell.y, -cell.x);
            amplitude *= 0.5f;
        }
        return height;
    }

    void synthVertex(int id, Vertex v, constant Params &p, thread Raster &f) {
        float2 uv = synthUV(v.uv.xy);
        if (id == 40 || id == 42) {
            f.clip = float4(2.0f * uv - 1.0f, 0.5f, 1);
        } else if (id == 43) {
            float travel = 2.0f * p.time;
            float phase = fract(travel) * 0.02f;
            float2 tiles = floor(uv * 50.0f + float2(0, travel));
            float edge = abs(2.0f * uv.x - 1.0f);
            float raised = max(0.0f, 2.0f * synthHeight(tiles * 0.1f) - saturate(0.8f - edge));
            raised *= (0.2f + 0.8f * edge * edge) * p.controls[3].x;
            float along = uv.y - phase;
            float3 local = v.point.xyz;
            local.y += raised * sqrt(max(0.0f, 1.05f - edge)) * along + 0.02f * edge * edge;
            local.z -= 2.0f * phase;
            f.world = (p.model * float4(local, 1)).xyz;
            f.clip = p.camera * float4(f.world, 1);
            float smoothEdge = raised >= 0.005f ? 1.0f : saturate(edge);
            f.extra = float4(along, 0.45f - 0.05f * uv.y, 0.45f - (0.75f - 0.7f * smoothEdge) * uv.y, 0);
        }
    }

    // Rotate the input hue in turns, preserving saturation. Decompose
    // RGB into an achromatic floor and a pure hue with the original chroma.
    float3 synthRotate(float3 rgb, float amount) {
        float low = min(rgb.x, min(rgb.y, rgb.z));
        float high = max(rgb.x, max(rgb.y, rgb.z));
        if (high <= low) return rgb;
        float span = high - low;
        float sector = high == rgb.x ? (rgb.y - rgb.z) / span :
                       high == rgb.y ? 2 + (rgb.z - rgb.x) / span : 4 + (rgb.x - rgb.y) / span;
        float3 cycle = fract((sector + float3(0, 4, 2)) / 6.0f + amount);
        return low + span * saturate(abs(6.0f * cycle - 3.0f) - 1.0f);
    }

    float4 synthColor(int id, Raster f, constant Params &p, texture2d<float> t0,
                      texture2d<float> t1, texture2d<float> t2, texture2d<float> t3) {
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
        constexpr sampler clampEdge(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
        float2 uv = synthUV(f.uv);
        float ratio = p.viewport.x / p.viewport.y;
        // Screen-space wear follows projected clip coordinates. Applying
        // the vertex UV inversion here as well would mirror it vertically.
        float2 grainUV = synthUV((f.clip.xy / p.viewport.xy - 0.5f) * float2(1.5f * ratio, 1.5f));
        float3 first = p.controls[0].rgb, second = p.controls[1].rgb;
        if (id == 40) {
            // This full-screen field derives its projection from UV0 itself.
            float2 repeatUV = f.uv * float2(50 * ratio, 50);
            float shift = p.time * 0.3f;
            float2 cell = floor(repeatUV);
            float2 left = (cell + floor(shift)) * 0.02f;
            float cloud = mix(t0.sample(tile, synthUV(left)).a, t0.sample(tile, synthUV(left + 0.02f)).a, fract(shift));
            float seconds = p.time * 0.001f;
            float2 origin = t3.sample(tile, float2(seconds, 1)).rg;
            float reset = fract(seconds * 64.0f);
            float ring = 60.0f * length(origin - cell * 0.02f) - 20.0f * reset;
            float field = smoothstep(0.4f, 0.7f, cloud);
            if (ring > 0 && ring < 3.141f) field -= 0.5f * sin(ring) * sin(3.141f * reset);
            float level = max(0.2f, field);
            float dots = smoothstep(level - 0.1f, level, t1.sample(tile, synthUV(repeatUV)).a);
            float vignette = 1 - smoothstep(0.0f, 1.0f, length(uv - 0.5f));
            float3 paper = pow(max(float3(0), first * (1 - dots * 0.1f)), float3(1 / max(vignette, 0.001f)));
            return float4(paper - saturate(t2.sample(tile, grainUV).a - paper), 1);
        }
        if (id == 41) {
            bool scrolling = p.controls[1].x > 0;
            float2 scaled = uv * 0.997f;
            if (scrolling) scaled.x *= 2;
            float4 mask = scrolling ? t0.sample(tile, synthUV(scaled - float2(p.time * 0.02f, 0)))
                                    : t0.sample(clampEdge, synthUV(scaled));
            float3 tinted = mask.b * synthRotate(first, 0.11f * mask.g);
            tinted -= saturate(t1.sample(tile, grainUV).a - tinted);
            float opacity = mask.a;
            if (scrolling) {
                float edge = scaled.x - 0.24f * ceil(4.0f * scaled.y);
                float cut = 1.1f * smoothstep(0.1f, 1.0f, edge);
                opacity *= edge > 1.1f ? 0.0f : smoothstep(cut - 0.15f, cut, mask.r);
            }
            return float4(tinted, opacity);
        }
        if (id == 42) {
            float2 drift = p.time * p.controls[2].xy;
            float4 layers = (uv.xyxy + drift.xxyy) * p.controls[3] * float4(ratio, 1, ratio, 1);
            float detail = t1.sample(tile, synthUV(layers.xy)).r * t1.sample(tile, synthUV(float2(-layers.w, layers.z))).r;
            float sky = 1 - smoothstep(0.0f, 0.5f, uv.y);
            float angle = saturate(2 * uv.x - 0.5f) * 2 * M_PI_F;
            float horizon = length((uv - float2(0.5f, 0.6f)) * float2(0.5f, 1.2f + 0.3f * cos(angle)));
            float halo = 1 - smoothstep(0.0f, 0.5f, horizon);
            return float4(first * (detail + sky * sky * (1 + 2 * detail)) + second * (2 * halo * halo), 1);
        }
        if (id == 43) {
            // Metal's viewport rows advance from the bottom of the scene
            // toward the top, reversing the editor's screen-space Y derivative.
            float3 normal = normalize(cross(dfdx(f.world), dfdy(f.world)));
            float3 toward = normalize(float3(0, -0.15f, -2) - f.world);
            float2 distance = abs(fract(50 * uv) - 0.5f);
            float2 stroke = smoothstep(min(f.extra.yz, float2(0.49999f)), float2(0.5f), distance);
            stroke += smoothstep(float2(0), float2(1), distance) * saturate(0.3f - uv.y);
            float fade = 1 - smoothstep(0.9f, 1.0f, f.extra.x);
            float depth = pow(saturate(uv.y), 0.8f);
            float3 lighting = first * (saturate(normal.z) * (1 - depth)) + second * saturate(dot(toward, normal));
            float3 fill = p.controls[2].rgb + lighting * p.controls[4].x;
            return float4(mix(fill, mix(first, second, depth), (stroke.x + stroke.y) * fade), fade);
        }
        float2 polar = 0.6f * (uv - 0.5f);
        float r2 = dot(polar, polar);
        float scan = polar.y + 0.1f;
        float wave = sin(200.0f * scan + p.time) + 8.0f * scan;
        float strip = 1.0f - smoothstep(0.0f, 0.005f, scan) * smoothstep(1.0f - max(scan, 0.00001f), 1.0f, wave);
        float haze = 1.0f - smoothstep(0.0f, 0.05f, scan) * smoothstep(-1.0f, 1.0f, wave);
        float disk = r2 < 0.05f ? strip : 0;
        float glow = 1 - smoothstep(0.045f, 0.08f, r2);
        float3 tint = mix(first, second, (polar.y + 0.125f) * 4.472136f);
        return float4(mix(second, tint, disk), max(disk, glow * glow * haze));
    }
    """
}
