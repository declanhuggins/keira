// SPDX-License-Identifier: MIT
import Foundation

/// A light sweeps across the projection of the image onto the direction of
/// travel. A painted delay changes the phase locally, not the opacity.
enum SurfaceShimmer {
    static func prepare(_ u: inout [SIMD4<Float>], time: Double) {
        let rate = Double(u[1].x).clamped(to: -128...128)
        let pause = Double(u[5].x).clamped(to: 0...1000)
        let cycle = 1 + abs(rate) * pause
        u[1].x = Float((time * rate + Double(u[7].x)).truncatingRemainder(dividingBy: cycle))
        u[5].x = Float(cycle)
    }

    static let source = """
    float3 shimmer(float2 uv, float2 extent, constant float4 *u,
                   texture2d<float> delay, texture2d<float> gradient) {
        constexpr sampler edge(address::clamp_to_edge, filter::linear);
        int flags = int(u[0].w);
        float clock = u[1].x;
        if (flags & 2) clock += delay.sample(edge, uv).r * u[8].x;
        float cycle = u[5].x;
        float phase = fract(clock / cycle) * cycle;
        bool mirrored = u[10].x != 0;
        if (phase > 1) return 0;
        float2 axis = extent * float2(cos(u[4].x), -sin(u[4].x));
        float p = dot(uv - 0.5f, axis) / (abs(axis.x) + abs(axis.y));
        float center = mirrored ? -0.5f * u[9].x * cos(2 * M_PI_F * phase) : phase - 0.5f;
        float x = (p - center) * max(0.001f, u[6].x);
        float3 glow = (flags & 4)
            ? gradient.sample(edge, float2(0.5f + x, 0.5f)).rgb
            : float3(exp(-320.0f * x * x));
        return glow * u[3].rgb;
    }
    """
}
