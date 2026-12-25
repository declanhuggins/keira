// SPDX-License-Identifier: MIT

import Foundation

enum MolecularShaders {
    // SHA-256 of vertex bytes, one zero byte and fragment bytes. Layout IDs
    // select fixed code, independent of filenames and project identity.
    static let layouts: [String: Int] = [
        "1581f5df4cd156a73c0c7df708d585e0aa32f41fc420a4402dfa12f9eb721f98": 20,
        "b56b7c13d0edf26c40bf249ac71277a7343e8b67b32021116537affa53c3759b": 21,
        "257daa0ccb30cd471419fc2275f29131bc6eff028cdb75527534506a6f17a2c5": 22,
        "2b5ffb749198032d77adaa3ea82f422fecb5d81f5f795402791d35bf15362242": 23,
        "9c58a39e6d2f357cd8b22e9de9a5d144e29c886d644fc125b9a7c2146efa1452": 24
    ]

    static func controls(id: Int, pass: Object, bindings: Bindings) throws -> [Track] {
        let samplerCount: Int
        let names: Set<String>
        switch id {
        case 20: (samplerCount, names) = (3, ["tint", "tint2"])
        case 21: (samplerCount, names) = (1, ["tint", "metal", "rough", "light"])
        case 22: (samplerCount, names) = (2, ["tint", "tint2"])
        case 23: (samplerCount, names) = (1, ["tint", "freq", "scroll speed"])
        case 24: (samplerCount, names) = (1, ["tint"])
        default: throw SceneDrawingError.unsupported("surface layout")
        }
        guard let textures = pass["textures"] as? [String], textures.count == samplerCount,
              textures.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 && !$0.lowercased().hasPrefix("_rt_") }),
              let constants = (pass.present("constantshadervalues") ?? Object()) as? Object,
              constants.count <= names.count,
              let combos = (pass.present("combos") ?? Object()) as? Object,
              combos.isEmpty || (id == 22 && combos.count == 1 && combos["GRADIENT_FADE"] != nil) else {
            throw SceneDrawingError.unsupported("surface samplers or combinations")
        }
        var values = Object()
        for (name, value) in try MaterialStep.parameters(pass, bindings: bindings) {
            let key = name.lowercased()
            guard names.contains(key), values.updateValue(value, forKey: key) == nil else {
                throw SceneDrawingError.unsupported("surface control")
            }
        }
        let gray = Vector(0.5, 0.5, 0.5, 1)
        let tint = try bindings.track(values, "tint", id <= 21 ? .white : gray, count: 3)
        switch id {
        case 20:
            return [tint, try bindings.track(values, "tint2", .zero, count: 3)]
        case 21:
            return try [tint, bindings.track(values, "metal", .zero), bindings.track(values, "rough", .zero),
                        bindings.track(values, "light", .zero)]
        case 22:
            let fade = try number(combos["GRADIENT_FADE"], field: "gradient fade", default: 0)
            guard fade == 0 || fade == 1 else { throw SceneDrawingError.unsupported("gradient fade mode") }
            return [tint, try bindings.track(values, "tint2", gray, count: 3), Track(Vector(repeating: fade))]
        case 23:
            return try [tint, bindings.track(values, "freq", .zero), bindings.track(values, "scroll speed", .zero)]
        default:
            return [tint]
        }
    }

    // All colors are straight, display-referred RGB at the material boundary.
    // The mesh pass owns the destination transfer and alpha compositing.
    static let source = """
    float3 molecularUnit(float3 v) {
        return v * rsqrt(max(dot(v, v), 1e-12f));
    }

    void molecularVertex(int id, Vertex v, constant Params &p, thread Raster &f) {
        if (id == 22) {
            // Both gradient layers cover the viewport regardless of the camera.
            f.clip = float4(f.uv * float2(2, -2) + float2(-1, 1), 0.5f, 1);
            return;
        }
        if (id == 23) {
            float scroll = clamp(p.controls[2].x, -1.0f, 1.0f);
            float distance = (1.0f - f.uv.y) * clamp(p.controls[1].x, 0.0f, 3.0f);
            f.uv.y = 1.0f - distance - fract(p.time * (0.1f * scroll));
            return;
        }
        if (id != 21 && id != 24) return;
        float3 local = v.point.xyz;
        if (id == 24) {
            // Screw motion. Advancing half a turn moves the shape by one
            // repeat distance, so positions and normals wrap together.
            float cycle = fract(0.1f * p.time);
            float a = cycle * M_PI_F;
            float2 basis = float2(cos(a), sin(a));
            float2x2 spin = float2x2(basis, float2(-basis.y, basis.x));
            local.xz = spin * local.xz;
            local.y += 0.5f * cycle;
            float3 axis = v.normal.xyz;
            axis.xz = spin * axis.xz;
            f.normal = molecularUnit((p.model * float4(axis, 0)).xyz);
        } else {
            // The signed U coordinate distinguishes the stationary shell
            // from radial fins. The wave keeps moving with silent input.
            // MDLV flips V at load for direct sampling. Displacement is
            // defined in the authored coordinates, before that conversion.
            float2 authored = float2(f.uv.x, 1.0f - f.uv.y);
            float phase = 4.0f * M_PI_F * (authored.x + authored.y);
            float pulse = max(0.0f, sin(phase + p.time));
            f.extra.x = 1.0f;
            if (f.uv.x < 0) {
                float energy = 0;
                for (uint i = 0; i < 16; ++i) energy += saturate(p.spectrum[i]);
                f.extra.x -= 0.4f * pulse + (0.3f / 16.0f) * energy;
            } else {
                float a = 0.4f * p.time + M_PI_F * 0.25f;
                float sweep = dot(float2(sin(a), cos(a)), authored) * (4.0f * M_PI_F * M_SQRT2_F);
                int band = clamp(int(8.01f + 7.98f * sin(p.time + sweep)), 0, 15);
                float beat = 0.75f * saturate(p.spectrum[band]);
                local *= (1.0f + 0.5f * pulse) * (1.0f + beat * beat);
            }
        }
        f.world = (p.model * float4(local, 1)).xyz;
        f.clip = p.camera * float4(f.world, 1);
    }

    float3 molecularLitSurface(Raster f, constant Params &p, float3 tint) {
        float3 n = molecularUnit(f.normal);
        float3 toLamp = p.lightPosition.xyz - f.world;
        float3 l = molecularUnit(toLamp);
        float3 h = molecularUnit(l + molecularUnit(p.eye.xyz - f.world));
        float strength = saturate(1.0f - length(toLamp) / max(1e-5f, p.lightColor.w));
        float metallic = saturate(p.controls[1].x), roughness = saturate(p.controls[2].x);
        float wrap = saturate(p.controls[3].x) * 0.5f;
        float diffuse = saturate(mix(dot(n, l), 1.0f, wrap));
        float3 incident = p.lightColor.rgb * strength;
        float3 indirect = mix(p.sky.rgb, p.ambient.rgb, 0.5f + 0.5f * n.y);
        float3 base = tint * (indirect + incident * (strength * diffuse)) * f.extra.x;
        // The moving fins modulate diffuse light only. The narrow lamp
        // highlight falls off once with distance and stays white.
        float power = mix(400.0f, 250.0f, metallic) * (1.0f - roughness) + 4.0f;
        float gloss = pow(saturate(dot(n, h)), power);
        float reflectance = mix(0.5f, 1.0f, metallic) * mix(1.0f, 0.1f, roughness);
        return base + incident * (gloss * reflectance);
    }

    float4 molecularColor(int id, Raster f, constant Params &p, texture2d<float> t0, texture2d<float> t1,
                          texture2d<float> t2, texture2d<float> t3) {
        constexpr sampler wrap(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
        float3 tint = clamp(p.controls[0].rgb, 0.0f, 64.0f);
        if (id == 21) return float4(molecularLitSurface(f, p, tint), 1);
        if (id == 23) return float4(tint * t0.sample(wrap, f.uv).a, 1);
        if (id == 24) {
            float facing = dot(molecularUnit(p.eye.xyz - f.world), molecularUnit(f.normal));
            return float4(tint * t0.sample(wrap, f.uv).rgb * (2.0f - facing), 1);
        }
        float3 other = clamp(p.controls[1].rgb, 0.0f, 64.0f);
        float latitude = abs(f.uv.y - 0.5f);
        float2 drift = float2(p.time, -p.time);
        if (id == 22) {
            // The screen gradient uses positive Y up. Convert only the
            // sampling coordinates, leaving the color ramp untouched.
            float2 uv = float2(f.uv.x, 1.0f - f.uv.y);
            float radius = length(f.uv - 0.5f);
            float vignette = 2.0f * (1.0f - smoothstep(0.0f, 1.2f, radius));
            float2 aspect = float2(p.viewport.x / max(p.viewport.y, 1.0f), 1);
            float cells = t1.sample(wrap, uv * aspect * 50.0f).a * smoothstep(0.1f, 0.7f, radius);
            float haze = t0.sample(wrap, uv + drift * 0.03f).a *
                         t0.sample(wrap, 2.0f * uv - drift * 0.0111f).a;
            float3 ramp = mix(tint, other, f.uv.y * f.uv.y);
            float coverage = p.controls[2].x == 0 ? 1.0f : smoothstep(0.2f, 0.45f, latitude);
            return float4(ramp * (1.96f * haze * haze + cells * 0.1f) * vignette, coverage);
        }
        // A narrow traveling interference band lights a tiled lattice.
        float2 cell = f.uv * float2(200, 100) + float2(0.2f * p.time, 0);
        float x = t1.sample(wrap, 2.0f * f.uv + 0.007f * drift).r;
        float y = t1.sample(wrap, 4.0f * f.uv - 0.005f * drift).r;
        float phase = smoothstep(0.25f, 0.30f, x * y);
        float edge = smoothstep(min(x, y), max(x, y) + 1e-6f, 0.30f);
        float ring = 4.0f * phase * (1.0f - phase) * (x < y ? edge : 1.0f - edge);
        float glint = ring * (1.0f - smoothstep(0.0f, 0.25f, latitude)) * (0.2f + t0.sample(wrap, cell).r);
        float haze = t1.sample(wrap, f.uv + 0.01f * drift, level(3.0f)).r *
                     t1.sample(wrap, f.uv - 0.005f * drift, level(2.0f)).r * (0.55f - 1.1f * latitude);
        float sun = smoothstep(0.02f, 0.20f, haze);
        float3 sky = mix(tint * (0.5f + haze), other + haze, sun);
        float line = t2.sample(wrap, cell).a * 0.1f * sun * (1.0f - sun);
        return float4(sky * (1.0f - glint) + tint * (10.0f * glint * glint) + line, 1);
    }
    """
}
