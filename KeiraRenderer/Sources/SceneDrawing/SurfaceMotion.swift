// SPDX-License-Identifier: MIT
import Foundation
import simd

/// Editor coordinates start at the top of an image. All wavelengths and
/// vector fields use normalized image coordinates, independent of the fitted
/// destination or the resolution chosen for a cached texture.
enum SurfaceMotion {
    /// Pack inverse projection rows into the spare components of the first
    /// three scalar controls. Singular quads leave the projection disabled.
    static func project(_ points: [Vector]?, into values: inout [SIMD4<Float>]) {
        values[5].y = 0
        guard let points, points.count == 4 else { return }
        let p = points.map { SIMD3<Double>($0.x, $0.y, 1) }
        let basis = simd_double3x3(columns: (p[1], p[3], p[2]))
        guard abs(basis.determinant) > 1e-9 else { return }
        let coefficients = basis.inverse * p[0]
        let transform = simd_double3x3(columns: (coefficients.x * p[1] - p[0],
                                                coefficients.y * p[3] - p[0], p[0]))
        guard abs(transform.determinant) > 1e-9 else { return }
        let rows = transform.inverse.transpose
        for i in 0..<3 {
            let row = SIMD3<Float>(rows[i])
            guard row.x.isFinite, row.y.isFinite, row.z.isFinite else { return }
            values[i + 1] = SIMD4(values[i + 1].x, row.x, row.y, row.z)
        }
        values[5].y = 1
    }

    /// Factor time out of the eight oscillators. Only one sine/cosine pair
    /// for the spatial phase remains per pixel, even for animated masks.
    static func sway(into values: inout [SIMD4<Float>]) {
        let t = Double(values[0].y) * Double(values[1].x)
        let horizontal = SIMD4<Double>(1, -0.16161616, 0.0083333, -0.00019841) * t
        let vertical = SIMD4<Double>(-0.5, 0.041666666, -0.0013888889, 0.000024801587) * t + 0.4
        values[7].y = values[8].x
        for i in 0..<4 {
            values[8][i] = Float(sin(horizontal[i]))
            values[9][i] = Float(cos(horizontal[i]))
            values[10][i] = Float(sin(vertical[i]))
            values[11][i] = Float(cos(vertical[i]))
        }
    }

    static let source = """
    float shakeProgress(float t, float phase, constant float4 *u) {
        if (u[7].x != 0) {
            float audio = u[7].y;
            if (u[5].x == 1) return 1 - audio;
            if (u[5].x == 2) return -audio;
            return audio;
        }
        // The two friction controls are exponents for the falling and
        // rising halves of the same displacement, not per-axis phases.
        float width = u[4].y - u[4].x;
        if (abs(width) < 0.000001f) return 0;
        float progress = 0;
        bool noise = u[6].x > 0;
        constexpr float4 rates(1, -0.16161616f, 0.0083333f, -0.00019841f);
        for (int i = 0; i < (noise ? 4 : 1); ++i) {
            float c;
            float h = 0.5f + 0.498f * sincos(t * rates[i] + phase, c);
            float friction = clamp(c < 0 ? u[3].x : u[3].y, 0.0f, 128.0f);
            if (friction != 1) h = c < 0 ? 1 - pow(1 - h, friction) : pow(h, friction);
            progress += h;
        }
        float value = saturate(((noise ? 0.5f : 1.0f) * progress - u[4].x) / width);
        if (u[5].x == 1) return value;
        if (u[5].x == 2) return value - 1;
        return 2 * value - 1;
    }

    float waveProfile(float theta, float power) {
        float level = sin(theta);
        if (power == 1) return level;
        return sign(level) * pow(abs(level), clamp(power, 0.01f, 16.0f));
    }

    bool projectSurface(thread float2 &coord, constant float4 *u) {
        float3 p(coord, 1);
        float depth = dot(p, u[3].yzw);
        if (depth <= 0.000001f) return false;
        coord = float2(dot(p, u[1].yzw), dot(p, u[2].yzw)) / depth;
        return all(isfinite(coord));
    }

    float2 transverseWave(float2 coord, float phase, float amplitude, constant float4 *u) {
        if (u[5].y > 0 && !projectSurface(coord, u)) return 0;
        float2 axis = float2(-sin(u[4].x), cos(u[4].x));
        float seconds = u[0].y;
        // Earlier waves vary with distance along the propagation axis.
        // Newer four-corner projections already changed the coordinates.
        float depth = abs(dot(coord - 0.5f, axis)) * u[5].z;
        float offset = waveProfile(seconds * u[1].x + phase + dot(coord,axis) * (u[3].x + depth), u[6].x);
        if (u[5].x == 1) {
            float2 second = float2(-sin(u[9].x), cos(u[9].x));
            float cycle = (seconds + u[10].x) * u[7].x + dot(coord,second) * u[8].x;
            offset *= waveProfile(cycle + phase, u[11].x);
        }
        // Motion is perpendicular to propagation. Undo the top-down Y
        // convention when returning a displacement for the Metal sampler.
        return axis.yx * (offset * (amplitude + depth));
    }

    float sumBands(float4 levels, float power) {
        if (power != 1) levels = sign(levels) * pow(abs(levels), float4(clamp(power, 0.001f, 16.0f)));
        return dot(levels, float4(1));
    }

    float2 foliageMotion(float2 coord, float noise, float2 extent, float2 rotation,
                         float strength, constant float4 *u) {
        float2 perpendicular(-rotation.y, rotation.x);
        float2 relative = coord.x * rotation + coord.y * perpendicular;
        float phase = (2 * M_PI_F * noise + dot(relative, float2(10, 5))) * u[5].x;
        float c;
        float s = sincos(phase, c);
        float2 motion(sumBands(u[8] * c + u[9] * s, u[7].x),
                      sumBands(u[10] * c + u[11] * s, u[7].x));
        if (u[7].y > 0) return motion * strength / extent;
        float aspect = max(u[6].x * extent.x / extent.y, 0.001f);
        float2 axis = rotation / aspect + perpendicular * aspect;
        return motion * axis * float2(1, -1) * (0.005f * strength * strength);
    }

    // TEX RG88 is represented by Core Graphics as gray plus alpha. The
    // second channel carries Y, and the first is premultiplied by it.
    float2 surfaceVector(float4 texel, int flags) {
        if (!(flags & 8)) return texel.rg;
        return float2(texel.a > 0 ? texel.r / texel.a : 0.498f, texel.a);
    }

    float2 paintedMotion(float2 uv, float2 extent, constant float4 *u, texture2d<float> mask,
                         texture2d<float> map, float2 rotation, float strength) {
        constexpr sampler edge(address::clamp_to_edge, filter::linear);
        constexpr sampler tile(address::repeat, filter::linear);
        int mode = int(u[0].x), flags = int(u[0].w);
        float2 coord(uv.x, 1 - uv.y);
        if (mode == 3) {
            float2 p = coord * u[3].x;
            float noise = (flags & 2) ? map.sample(tile,float2(p.x, 1 - p.y)).g : 0;
            return foliageMotion(coord, noise, extent, rotation, strength, u);
        }
        float phase = (flags & 2) ? map.sample(edge,uv).r * 2 * M_PI_F : 0;
        if (mode == 2) return transverseWave(coord, phase, strength * strength, u);
        if (!(flags & 1)) return 0;
        float2 axis = (surfaceVector(mask.sample(edge, uv), flags) - 0.498f) * float2(2, -2);
        return axis * shakeProgress(u[0].y * u[1].x, phase, u) * (strength * strength);
    }

    float4 reflectedSurface(float2 uv, float4 base, texture2d<float> image,
                            constant float4 *u, float coverage) {
        if (coverage <= 0) return base;
        constexpr sampler edge(address::clamp_to_edge, filter::linear);
        float2 lookup(uv.x, 1 - uv.y);
        if (u[5].y > 0) {
            if (!projectSurface(lookup, u) || any(lookup < 0) || any(lookup > 1)) return base;
        } else {
            // Offset and flip in local image space, then rotate once.
            float2 p = uv - float2(0.5f, 0.5f + u[3].x);
            float c;
            float s = sincos(u[1].x, c);
            lookup = 0.5f + float2(c * p.x - s * p.y, -s * p.x - c * p.y);
        }
        float4 reflected = image.sample(edge,lookup);
        int blend = int(clamp(u[4].x, 0.0f, 32.0f));
        float3 rgb = blendRGB(base.rgb, reflected.rgb, blend);
        // Limit additive light before applying the painted coverage.
        // A faint reflection should leave detail in bright sand and foam.
        if (blend == 9) rgb = min(rgb, float3(1));
        return float4(mix(base.rgb, rgb, coverage), saturate(base.a + coverage * reflected.a));
    }
    """
}
