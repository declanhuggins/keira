// SPDX-License-Identifier: MIT

import Foundation

/// IDs identify exact vertex and fragment byte pairs. The shader source
/// below is a fixed program. No scene bytes enter the Metal compiler.
enum VehicleShaders {
    static let layouts: [String: Int] = [
        "1c90e9d604761f7a7208e6c8f054c93b8dbbe746a4d47ac80fad3da4eea4de9e": 1, // Paint and glass
        "a795ad8a4189848d555f5dea4e059c781b9c6b4aa7b8a19b91a9ea36ed43eacc": 2, // Dome
        "69c136cdb57f82979dd842d60971588e5e1541bd59f053135943911c4f479eb5": 3, // Reflective floor
        "2ef36ecd35ead0b654c81cbd4166e4283f2406fad3881efb98f3753460d5dcd8": 4, // Contact shadow
        "f8439445eb3094155003de5e7d93807168b43b85af619d28d8cd608e9c4e13b5": 5, // Hull and emission
        "e020db6ae9554dab381451a0e5d781a9ce2b02c86aece6e1fd50ebfdd9928aaf": 6, // Exhaust
        "7f62b61e2d1936f0bcc13c1b81f1f7d40f2322fa08fefe30174c2c168b615d9a": 7, // Aurora
        "e223678762276b95306e31edc282995bd97a73c8d9dd0d8e038f28b98e4a95ef": 8, // Lightning
        "51f3e0c81e32b79eed748d2cfc081531e9871686a2dd0bb22931b94a43fa08b0": 9, // Skybox
    ]

    private static func canonical(_ values: Object, allowing keys: Set<String>) throws -> Object {
        guard values.count <= keys.count else { throw SceneDrawingError.unsupported("mesh control count") }
        var result = Object()
        for (key, value) in values {
            guard key.utf8.count <= 64, keys.contains(key.lowercased()) else {
                throw SceneDrawingError.unsupported("mesh control")
            }
            guard result.updateValue(value, forKey: key.lowercased()) == nil else {
                throw SceneDrawingError.invalid("duplicate mesh control")
            }
        }
        return result
    }

    static func controls(id: Int, pass: Object, bindings: Bindings) throws -> [Track] {
        try pass.rejectActive(["vertexshader"])
        guard (1...9).contains(id),
              let slots = (pass.present("textures") ?? []) as? [String],
              let combinations = (pass.present("combos") ?? Object()) as? Object,
              pass.present("constantshadervalues") == nil || pass["constantshadervalues"] is Object else {
            throw SceneDrawingError.unsupported("mesh layout")
        }
        let coat: Set<String> = ["metal", "paintwork", "normalmap", "tex1format", "specularalpha", "maskpaintcolor"]
        let allowed: Set<String> = id == 1 ? coat : (id == 5 ? ["selfillum"] : [])
        let options = try canonical(combinations, allowing: allowed)
        func bit(_ key: String) throws -> Double {
            let value = try bindings.scalar(options, key)
            guard value == 0 || value == 1 else { throw SceneDrawingError.unsupported("mesh option") }
            return value
        }
        let normal = try bit("normalmap")
        let slotCount: Int
        switch id {
        case 1: slotCount = normal == 1 ? 2 : 1
        case 2, 4: slotCount = 0
        case 3: slotCount = 2
        default: slotCount = 1
        }
        guard slots.count == slotCount else { throw SceneDrawingError.invalid("mesh sampler count") }
        for (slot, value) in slots.enumerated() {
            guard !value.isEmpty, value.utf8.count <= 1024 else { throw SceneDrawingError.invalid("mesh texture") }
            let name = value.lowercased()
            if id == 3 && slot == 1 {
                guard name == "_rt_reflection" else { throw SceneDrawingError.unsupported("mesh reflection source") }
            } else if name.hasPrefix("_rt_") {
                throw SceneDrawingError.unsupported("mesh texture source")
            }
        }

        let surface: Set<String> = ["paintcolor", "paintcolorstripes", "ambientcolor", "specularstrength",
                                    "specularpower", "specularsinescale"]
        let fields: Set<String> = id == 1 ? surface : (id == 2 ? ["tint"] : [])
        let parameters = try canonical(MaterialStep.parameters(pass, bindings: bindings), allowing: fields)
        func color(_ name: String, _ base: Vector) throws -> Track {
            try bindings.track(parameters, name, base, count: 3)
        }
        switch id {
        case 1:
            let format = try bindings.scalar(options, "tex1format", 4)
            guard [0, 4, 6, 7, 8].contains(format) else { throw SceneDrawingError.unsupported("mesh normal encoding") }
            let glass = try pass.text("blending", default: "normal").lowercased() == "translucent"
            return try [
                color("paintcolor", .white), color("paintcolorstripes", .zero), color("ambientcolor", .white),
                bindings.track(parameters, "specularstrength", .white),
                bindings.track(parameters, "specularpower", Vector(repeating: 6)),
                bindings.track(parameters, "specularsinescale", Vector(repeating: 15)),
                Track(Vector(bit("metal"), bit("paintwork"), normal, bit("specularalpha"))),
                Track(Vector(bit("maskpaintcolor"), format, glass ? 0.4 : 1, 0))
            ]
        case 2:
            return try [color("tint", Vector(0.315, 0.135, 0.1125, 1))]
        case 5:
            return try [Track(Vector(repeating: bit("selfillum")))]
        default:
            return []
        }
    }

    static let source = """
    float3 vehicleUnit(float3 v) {
        return v * rsqrt(max(1.0e-16f, dot(v, v)));
    }

    void vehicleVertex(int id, Vertex v, constant Params &p, thread Raster &f) {
        float2 uv = f.uv;
        if (id == 4) {
            // The shadow mesh places vertices along the penumbra. Interpolate
            // their opacity, so sparse edges do not get a second falloff.
            f.extra.x = 0.8f * uv.y * uv.y;
        } else if (id == 5) {
            // Interpolate heat from the actual engine attachment points.
            f.extra.x = 0;
            for (uint i = 1; i <= 3; ++i) {
                float4 nozzle = p.controls[i];
                if (nozzle.w > 0) f.extra.x += saturate(1 - distance(nozzle.xyz, f.world) * 2);
            }
        } else if (id == 6) {
            // The inner and outer exhaust strips have independent frequencies.
            float cycle = p.time * (uv.x < 0.5f ? 5.0f : 15.0f);
            float pulse = sin(cycle);
            float3 plume = v.point.xyz;
            plume.xy *= 1.0f - (1.0f - pulse) * (1.0f - uv.y) * 0.05f;
            plume.z += (1 + uv.y * cos(cycle)) * 0.02f;
            f.world = (p.model * float4(plume, 1)).xyz;
            f.clip = p.camera * float4(f.world, 1);
            f.extra.x = 0.75f + pulse * 0.25f;
        } else if (id >= 7 && id <= 9) {
            // Infinite scenery follows the eye, independently of camera rotation.
            float3 backdrop = v.point.xyz;
            if (id == 7) {
                float2 ripple = uv.x * float2(5, 3) + 0.1f * p.time;
                backdrop.xy += sin(ripple) * float2(0.05f, 0.02f);
                f.extra.xyz = uv.x * float3(5.7f, 0.5f, 8.3f)
                            + fract(p.time * float3(0.05f, 0.04f, -0.03f));
                f.extra.w = 0.6f * smoothstep(0.0f, 0.1f, min(uv.x, 1 - uv.x));
            } else if (id == 8) {
                float2 page = float2(uv.x, 1 - uv.y);
                f.extra = float4(page * 0.777f, page.yx * 0.3f + float2(sin(p.time + 1.7f) * 0.1f,
                                                                       cos(p.time) * 0.22f));
            }
            f.world = backdrop + p.eye.xyz;
            f.clip = p.camera * float4(f.world, 1);
        }
    }

    // Build an orthogonal frame from the perspective-correct UV gradients.
    // Mirrored islands retain handedness and collapsed UVs use the face normal.
    float3 vehicleNormal(Raster f, float4 packed, float encoding) {
        float3 n = vehicleUnit(f.normal);
        float3 a = dfdx(f.world), b = dfdy(f.world);
        float2 x = dfdx(f.uv), y = dfdy(f.uv);
        float det = x.x * y.y - y.x * x.y;
        float3 t = (a * y.y - b * x.y) * sign(det);
        t -= n * dot(n, t);
        if (abs(det) < 1.0e-15f || dot(t, t) < 1.0e-16f) return n;
        t = vehicleUnit(t);
        float3 bitangent = cross(n, t);
        // The loader already inverts V. Follow increasing V in the sampled
        // texture even when its island is mirrored.
        if (dot(bitangent, (b * x.x - a * y.x) * sign(det)) < 0) bitangent = -bitangent;
        float2 slopes = (encoding == 8 || encoding == 0 ? packed.rg : packed.ag) * 2 - 1;
        float rise = sqrt(saturate(1 - dot(slopes, slopes)));
        return vehicleUnit(n * rise + t * slopes.x + bitangent * slopes.y);
    }

    float4 vehicleCoat(Raster f, constant Params &p, float4 map, texture2d<float> normals) {
        constexpr sampler wrap(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
        float4 bits = p.controls[6], optics = p.controls[7];
        float3 n = vehicleUnit(f.normal);
        if (bits.z > 0) n = vehicleNormal(f, normals.sample(wrap, f.uv), optics.y);
        float3 paint = p.controls[0].rgb;
        if (bits.y > 0) {
            // The base map stores a stripe mask and baked shading.
            paint = map.g * mix(paint, p.controls[1].rgb, map.r);
        } else {
            if (optics.x > 0 && map.a < 0.5f) paint = float3(1);
            paint *= map.rgb;
        }
        float3 sun = vehicleUnit(float3(1));
        float3 eye = vehicleUnit(p.eye.xyz - f.world);
        float gloss = pow(max(1.0e-6f, dot(n, vehicleUnit(eye + sun))), clamp(p.controls[4].x, 0.0f, 512.0f));
        if (bits.x > 0) gloss *= smoothstep(0.0f, 0.1f, sin(gloss * p.controls[5].x));
        gloss *= p.controls[3].x * (bits.w > 0 ? map.a : 1.0f);
        float diffuse = saturate(dot(n, sun));
        float3 irradiance = 0.2f * p.controls[2].rgb + 0.9f * diffuse * diffuse;
        // Limit the SDR highlight before alpha blending. A glass highlight
        // cannot contribute more than the coverage of the pane.
        float3 color = paint * irradiance + gloss;
        return float4(p.displayOutput > 0 ? saturate(color) : color, optics.z);
    }

    float3 vehicleHull(Raster f, constant Params &p, float3 color) {
        if (p.controls[0].x > 0) return color * 1.5f;
        float3 key = vehicleUnit(float3(-1, 1, 1));
        float3 n = vehicleUnit(f.normal);
        float3 view = vehicleUnit(p.eye.xyz - f.world);
        float exponent = 25.0f + 100.0f * (1 - smoothstep(0.15f, 0.3f, color.r));
        float lobe = pow(saturate(dot(n, vehicleUnit(key + view))), exponent);
        float3 light = (saturate(dot(n, key)) + 2 * lobe) * float3(1.15f, 1.1f, 1);
        light += max(0.0f, -n.y * 3) * float3(0.4f, 0.45f, 0.55f);
        light += float3(15, 6, 1) * f.extra.x;
        return color * light;
    }

    float4 vehicleColor(int id, Raster f, constant Params &p, texture2d<float> t0, texture2d<float> t1,
                        texture2d<float> t2, texture2d<float> t3) {
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        if (id == 2) return float4(p.controls[0].rgb * (1.0f - (2.0f / 3.0f) * f.uv.y), 1);
        if (id == 4) return float4(0, 0, 0, f.extra.x);
        if (id == 7) {
            float3 a = t0.sample(tile, float2(f.extra.x, f.uv.y)).rgb;
            float3 b = t0.sample(tile, float2(f.extra.z, f.uv.y)).rgb;
            float3 modulation = t0.sample(tile, float2(f.extra.y, f.uv.y)).rgb;
            return float4(mix(a, b * modulation, modulation.r), f.extra.w);
        }
        if (id == 8) {
            float s = t0.sample(tile, float2(f.extra.x, 1 - f.extra.y)).r;
            s *= t0.sample(tile, float2(f.extra.z, 1 - f.extra.w)).r;
            return float4(mix(float3(0.6f, 0.5f, 0.4f), float3(0.1f, 0.3f, 1), s), s);
        }
        float4 texel = t0.sample(tile, f.uv);
        if (id == 1) return vehicleCoat(f, p, texel, t1);
        if (id == 3) {
            float2 slope = texel.gb * 2 - 1;
            float2 screen = f.clip.xy / p.viewport.xy;
            float3 reflection = t1.sample(edge, screen + slope * 0.02f).rgb;
            float3 floorNormal = vehicleUnit(float3(slope.x, 1, -slope.y));
            float3 h = vehicleUnit(vehicleUnit(float3(1)) + vehicleUnit(p.eye.xyz - f.world));
            float sparkle = 0.2f * pow(saturate(dot(floorNormal, h)), 100.0f);
            float fade = saturate(1 - length(f.local.xz) / 3.0f);
            float3 color = reflection * (1 + texel.r) + sparkle;
            return float4(p.displayOutput > 0 ? saturate(color) : color, fade);
        }
        if (id == 5) return float4(vehicleHull(f, p, texel.rgb), 1);
        if (id == 6) return float4(texel.rgb * ((1 - f.uv.y) * f.extra.x), 1);
        return float4(texel.rgb, 1);
    }
    """
}
