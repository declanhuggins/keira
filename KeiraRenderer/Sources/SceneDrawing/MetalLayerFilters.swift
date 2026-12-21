// SPDX-License-Identifier: MIT
import CoreImage

// Host-only operation codes. A wallpaper cannot submit a kernel or uniforms.
extension SurfaceRenderer {
    static let nitroMode: Float = 29
    static let blurMode: Float = 30
    static let coarseMode: Float = 31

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
              spacing: CGSize = CGSize(width: 1, height: 1)) throws -> CIImage {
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
        values[0] = SIMD4(Self.blurMode, Float((radius + 1) / 2), Float(1 / total), mask == nil ? 0 : 1)
        return try apply([input, mask?.frame(at: time), nil, nil], uniforms: values,
                         immutableMaps: mask?.isAnimated == false ? 1 : 0,
                         normalizedMaps: mask?.normalizedArtwork == true ? 1 : 0)
    }
}

enum MetalLayerFilters {
    static let source = """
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

    kernel void surfaceBlur(texture2d<float> source [[texture(0)]],
                            texture2d<float, access::write> target [[texture(1)]],
                            constant float4 *u [[buffer(0)]], uint2 xy [[thread_position_in_grid]]) {
        float2 size = float2(target.get_width(), target.get_height());
        target.write(blurred(source,(float2(xy)+0.5f)/size,float2(1/size.x,0),u),xy);
    }
    """
}
