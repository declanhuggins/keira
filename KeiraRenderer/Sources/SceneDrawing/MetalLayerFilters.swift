// SPDX-License-Identifier: MIT
import CoreImage

// Host-only operation codes. A wallpaper cannot submit a kernel or uniforms.
extension SurfaceRenderer {
    static let nitroMode: Float = 29
    static let blurMode: Float = 30
    static let coarseMode: Float = 31
    static let projectedNoiseMode: Float = 40

    func projectedNoise(_ input: CIImage, frame f: WorkshopFrame, flags: [String: Double],
                        noise: CIImage, reference: CIImage?) throws -> CIImage {
        let points = try (0...3).map { i -> Vector in
            guard let point = f.values["point\(i)"] else { throw SceneDrawingError.invalid("noise projection") }
            return Vector(point.x.clamped(to: -2...3), point.y.clamped(to: -2...3), 0, 0)
        }
        for i in 0..<4 {
            let a = points[i], b = points[(i + 1) % 4], c = points[(i + 2) % 4]
            guard (b.x-a.x) * (c.y-a.y) - (b.y-a.y) * (c.x-a.x) > 1e-9 else {
                throw SceneDrawingError.invalid("noise projection")
            }
        }
        var u = [SIMD4<Float>](repeating: .zero, count: 12)
        SurfaceMotion.project(points, into: &u)
        guard u[5].y == 1 else { throw SceneDrawingError.invalid("noise projection") }
        let phase = f.scalar("scrollspeed") * f.time
        let angle = f.scalar("scrollirection")
        let offset = f.values["offset"] ?? .zero, scale = f.values["scale"] ?? .white
        let range = f.values["thresholds"] ?? Vector(0,1,0,0)
        let shift = f.scalar("thresholdsoffset")
        let magnitude = f.scalar("magnitude", 1)
        u[0] = SIMD4(Self.projectedNoiseMode, Float(f.factor("opacity")), Float(f.factor("depthfade", 0)), 0)
        u[1].x = Float(f.scalar("fractals", 3).clamped(to: 1...10))
        u[2].x = Float(f.factor("fractalinfluence", 0.5))
        u[3].x = Float(f.scalar("fractalscaling", 2).clamped(to: 1...4))
        u[4] = SIMD4(Float(scale.x.clamped(to: -16...16)), Float(scale.y.clamped(to: -16...16)),
                     Float((offset.x + phase * sin(angle)).truncatingRemainder(dividingBy: 128)),
                     Float((offset.y + phase * cos(angle)).truncatingRemainder(dividingBy: 128)))
        u[5].x = Float((f.time * f.scalar("animationspeed") + f.scalar("seed")).truncatingRemainder(dividingBy: 128))
        u[5].z = flags["WORLEYMIX"] == 1 ? 1 : 0
        u[5].w = flags["WRITEALPHA"] == 1 ? 1 : 0
        u[6] = SIMD4(Float((range.x+shift).clamped(to: -16...16)), Float((range.y+shift).clamped(to: -16...16)),
                     Float(magnitude.clamped(to: -16...16)), Float(f.scalar("exponent", 1).clamped(to: 0.1...8)))
        let low = f.values["colorlow"] ?? .zero, high = f.values["colorhigh"] ?? .white
        for i in 0..<3 {
            u[7][i] = Float(low[i].clamped(to: 0...4))
            u[8][i] = Float(high[i].clamped(to: 0...4))
        }
        u[7].w = reference == nil ? 0 : 1
        u[8].w = Float(f.factor("gradient"))
        u[9].x = flags["LAYERED"] == 1 ? 1 : 0
        return try apply([input, nil, noise, reference], uniforms: u, immutableMaps: 2, normalizedMaps: 2)
    }

    /// The two scrolling samples share one immutable noise field. Preserve
    /// premultiplication through the screen blend and optional matte write.
    func nitro(_ input: CIImage, noise: CIImage, mask: Texture?, frame: WorkshopFrame,
               writeAlpha: Bool) throws -> CIImage {
        let speed = frame.values["speed"] ?? Vector(-0.1, 0.7, 0.1, -0.5)
        let scale = frame.values["scale"] ?? Vector(1, 2, 0, 0)
        let range = frame.values["bounds"] ?? Vector(0, 1, 0, 0)
        let contrast = (1 + frame.factor("smoothness", 0) * 2) / abs(range.y - range.x).clamped(to: 0.1...1)
        var values = [SIMD4<Float>](repeating: .zero, count: 12)
        values[0] = SIMD4(Self.nitroMode, 0, 0, mask == nil ? 0 : 1)
        for i in 0..<4 { values[1][i] = Float((frame.time * speed[i]).truncatingRemainder(dividingBy: 1)) }
        values[2] = SIMD4(Float(abs(scale.x).clamped(to: 0.01...64)), Float(abs(scale.y).clamped(to: 0.01...64)),
                          Float(contrast), Float(1 - (range.x + range.y) * 0.5))
        let start = frame.values["colorstart"] ?? .zero, end = frame.values["colorend"] ?? .white
        for i in 0..<3 {
            values[3][i] = Float(start[i].clamped(to: 0...4))
            values[4][i] = Float(end[i].clamped(to: 0...4))
        }
        values[5] = SIMD4(0, 0, Float(frame.factor("multiply")), writeAlpha ? 1 : 0)
        return try apply([input, mask?.frame(at: frame.time), noise, nil], uniforms: values,
                         immutableMaps: mask?.isAnimated == false ? 3 : 2,
                         normalizedMaps: mask?.normalizedArtwork == true ? 3 : 2)
    }

    /// Pair adjacent Gaussian taps into one bilinear sample on each side.
    /// The red mask is applied only after the second pass.
    func blur(_ input: CIImage, sigma: Double, mask: Texture?, time: Double,
              spacing: CGSize = CGSize(width: 1, height: 1), composite: Bool = false) throws -> CIImage {
        guard (0.1...4).contains(sigma) else { throw SceneDrawingError.invalid("blur radius") }
        var values = [SIMD4<Float>](repeating: .zero, count: 12)
        let radius = Int(ceil(3 * sigma))
        func weight(_ i: Int) -> Double { exp(-Double(i * i) / (2 * sigma * sigma)) }
        var total = 1.0
        for i in stride(from: 1, through: radius, by: 2) {
            let first = weight(i)
            let second = i < radius ? weight(i + 1) : 0
            total += 2 * (first + second)
            let offset = Double(i) + second / (first + second)
            values[i / 2 + 1] = SIMD4(Float(offset * spacing.width), Float(first + second),
                                      Float(offset * spacing.height), 0)
        }
        let count = (radius + 1) / 2
        values[0] = SIMD4(Self.blurMode, Float(count), Float(1 / total), mask == nil ? 0 : 1)
        // When all paired taps lie in the first texel interval, bilinear
        // interpolation is linear in the offset. Collapse the weighted
        // offsets to the exact contribution of the two adjacent pixels.
        if values[count].x <= 1, values[count].z <= 1 {
            var side = SIMD2<Float>.zero
            for tap in values[1...count] { side += SIMD2(tap.x, tap.z) * tap.y }
            side *= values[0].z
            values[11] = SIMD4(side.x, side.y, 0, 1)
        }
        if composite { values[11].z = 1 }
        return try apply([input, mask?.frame(at: time), nil, nil], uniforms: values,
                         immutableMaps: mask?.isAnimated == false ? 1 : 0,
                         normalizedMaps: mask?.normalizedArtwork == true ? 1 : 0)
    }
}

enum MetalLayerFilters {
    static let source = """
    // Animate the field in its projected plane. A tiled scalar field forms
    // the broad shapes, with cellular edges from the closest jittered site.
    float4 projectedNoise(float4 base, float2 uv, texture2d<float> field, texture2d<float> reference,
                          constant float4 *u) {
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 p(uv.x, 1.0f - uv.y);
        if (!projectSurface(p, u) || any(p < 0) || any(p > 1)) return base;
        float2 point = (p + u[4].zw) * u[4].xy * 12;
        float2 drift = float2(u[5].x, -u[5].x);
        float weight = 1, sum = 0, total = 0, energy = 0;
        float2 q = point;
        for (int i = 0; i < int(u[1].x); ++i) {
            float2 t = q + drift * float(i + 1);
            float2 local = fract(t);
            float2 sampleAt = floor(t) + local * local * (3 - 2 * local) + 0.5f;
            sum += field.sample(tile, sampleAt / 128.0f).r * weight;
            total += weight;
            energy += weight * weight;
            weight *= u[2].x;
            q *= u[3].x;
        }
        float level = sum / total;
        if (u[5].z != 0) {
            float2 cell = floor(point + drift);
            float d = 2;
            for (int j = -1; j <= 1; ++j) for (int i = -1; i <= 1; ++i) {
                float2 s = cell + float2(i, j);
                float2 anchor = (s + 0.5f) / 128.0f;
                float2 site(field.sample(tile, anchor).r, field.sample(tile, anchor + 0.5f).r);
                float2 delta = s + site - (point + drift);
                d = min(d, dot(delta, delta));
            }
            level = mix(level, saturate(sqrt(d)), 0.4f);
        }
        // Renormalize the contrast lost when adding independent octaves.
        // A layered field uses the signed noise range before thresholding.
        level = 0.5f + (level - 0.5f) * (total * rsqrt(energy));
        if (u[9].x > 0) level = 2 * level - 1;
        float span = u[6].y - u[6].x;
        float amount = saturate((level * u[6].z - u[6].x) / (abs(span) < 0.01f ? 0.01f : span));
        float value = pow(smoothstep(0.0f, 1.0f, amount), u[6].w);
        float3 high = u[8].rgb;
        if (u[7].w != 0) high = mix(u[7].rgb, high, saturate(reference.sample(edge, uv).rgb));
        float3 hue = mix(u[7].rgb, high, mix(1.0f, value, u[8].w));
        float depth = 1.0f - u[0].z * p.y * p.y;
        float opacity = u[0].y * depth * (u[5].w > 0 ? value : 1.0f);
        return mix(base, float4(hue, 1), opacity);
    }

    float4 nitroSample(float4 base, texture2d<float> noise, float2 uv, constant float4 *u) {
        constexpr sampler tile(coord::normalized, address::repeat, filter::linear);
        float a = noise.sample(tile,(uv - u[1].xy) * u[2].xy).r;
        float b = noise.sample(tile,(uv - u[1].zw) * u[2].xy).r;
        float field = saturate((a * b - 0.5f) * u[2].z + u[2].w);
        float3 flame = mix(u[3].rgb, u[4].rgb, field);
        float4 screen = float4(base.rgb + flame * (1 - base.rgb), 1);
        return u[5].w > 0 ? screen : screen * base.a;
    }

    kernel void quarterBlur(texture2d<float> image [[texture(0)]],
                            texture2d<float, access::write> out [[texture(1)]],
                            constant float4 *u [[buffer(0)]], constant uint &stage [[buffer(1)]],
                            uint2 xy [[thread_position_in_grid]]) {
        constexpr sampler edge(address::clamp_to_edge, filter::linear);
        float2 size = float2(out.get_width(), out.get_height());
        float2 p = (float2(xy)+0.5f)/size;
        float4 sum;
        if (stage == 0) {
            // Four bilinear footprints cover a four-by-four source tile.
            float2 d = 0.25f / size;
            sum = 0.25f * (image.sample(edge,p+d) + image.sample(edge,p-d)
                         + image.sample(edge,p+float2(d.x,-d.y)) + image.sample(edge,p+float2(-d.x,d.y)));
        } else {
            float2 axis = (stage == 1 ? float2(u[1].x,0) : float2(0,u[1].y)) / size;
            sum = image.sample(edge,p);
            for (int i=1; i<=min(int(u[0].y),6); ++i) {
                float2 delta = axis * float(i);
                sum += u[3+i].x * (image.sample(edge,p+delta) + image.sample(edge,p-delta));
            }
            sum *= u[10].x;
        }
        out.write(sum,xy);
    }

    float4 combineBlur(float4 base, texture2d<float> filtered, float2 p, float2 size, constant float4 *u) {
        constexpr sampler edge(address::clamp_to_edge, filter::linear);
        int mode = int(u[3].x);
        if (u[10].z > 0) {
            // Local Contrast adds the difference from the neighborhood
            // mean. Unpremultiply the mean to avoid halos at cutouts.
            float4 mean = filtered.sample(edge, p);
            float3 detail = base.rgb - mean.rgb * (base.a / max(0.000001f, mean.a));
            if (u[10].z == 2) detail = float3(dot(detail, float3(0.2126f, 0.7152f, 0.0722f)));
            return float4(max(float3(0), base.rgb + u[10].y * detail), base.a);
        }
        float4 layer = filtered.sample(edge,p - (mode == 0 ? float2(0) : u[3].zw / size));
        layer.rgb *= u[2].rgb;
        if (u[0].z == 0) {
            layer.rgb *= base.a / max(0.000001f, layer.a);
            layer.a = base.a;
        }
        if (mode == 0) return layer;
        layer *= u[2].w;
        if (mode == 1) return composite(base,layer,u[3].y);
        float4 outline = layer * (1-base.a);
        return mode == 2 ? base + outline : outline;
    }

    float4 blurred(texture2d<float> source, float2 uv, float2 step, constant float4 *u) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 sum = source.sample(edge, uv);
        for (int i=1; i<=min(int(u[0].y),6); ++i) {
            float2 offset = step * u[i].xz;
            sum += u[i].y * (source.sample(edge, uv + offset) + source.sample(edge, uv - offset));
        }
        return sum * u[0].z;
    }

    // A separable 3x3 tent. The horizontal result retains the same
    // half-float rounding as the normal intermediate attachment.
    float4 narrowBlur(texture2d<float> source, float2 uv, float2 step, float2 side) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 rows[3];
        for (int i = 0; i < 3; ++i) {
            float2 p = uv + float2(0, (i-1)*step.y);
            float4 center = source.sample(edge, p);
            float4 pair = source.sample(edge, p - float2(step.x,0)) + source.sample(edge, p + float2(step.x,0));
            rows[i] = float4(half4(center + (pair - 2*center) * side.x));
        }
        return rows[1] + (rows[0] + rows[2] - 2*rows[1]) * side.y;
    }

    kernel void surfaceBlur(texture2d<float> source [[texture(0)]],
                            texture2d<float, access::write> target [[texture(1)]],
                            constant float4 *u [[buffer(0)]], uint2 xy [[thread_position_in_grid]]) {
        float2 size = float2(target.get_width(), target.get_height());
        target.write(blurred(source,(float2(xy)+0.5f)/size,float2(1/size.x,0),u),xy);
    }
    """
}
