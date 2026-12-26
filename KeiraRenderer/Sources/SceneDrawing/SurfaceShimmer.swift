// SPDX-License-Identifier: MIT
import Foundation

/// Sweep a gradient in the image's rotated, top-left texture coordinates.
/// The delay sets the repeat distance in tiles, independent of playback speed.
enum SurfaceShimmer {
    static func prepare(_ u: inout [SIMD4<Float>], time: Double) {
        let rate = Double(u[1].x).clamped(to: -128...128)
        let scale = Double(u[6].x).clamped(to: 0.001...1000)
        let cycle = scale * Double(u[5].x).clamped(to: 0.001...1000)
        let period = u[10].x == 0 ? cycle : 2 * Double.pi
        u[1].x = Float(rate)
        u[1].y = Float((time * rate).truncatingRemainder(dividingBy: period))
        u[5].x = Float(cycle)
        u[6].x = Float(scale)
    }

    static let source = """
    float3 shimmer(float2 uv, constant float4 *u, texture2d<float> delay, texture2d<float> gradient) {
        constexpr sampler edge(address::clamp_to_edge, filter::linear);
        int flags = int(u[0].w);
        float local = (flags & 2) ? delay.sample(edge, uv).r * u[8].x : 0;
        float shift = u[10].x == 0 ? u[1].y + local * u[1].x : u[9].x * sin(u[1].y + local);
        float2 direction(sin(u[4].x), cos(u[4].x));
        float2 point = float2(uv.x, 1 - uv.y) * u[6].x;
        float along = dot(point, direction * float2(1, -1)) + shift + u[7].x;
        float across = dot(point, direction.yx);
        // During the pause the gradient holds its first column.
        float phase = fract(along / u[5].x) * u[5].x;
        float x = phase < 1 ? phase : 0;
        if (flags & 4) return gradient.sample(edge, float2(x, 1 - fract(across))).rgb;
        // Loose projects may lack the built-in gradient.
        float distance = x - 0.66f;
        return float3(exp(-320.0f * distance * distance));
    }
    """
}
