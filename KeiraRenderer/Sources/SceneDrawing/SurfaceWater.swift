// SPDX-License-Identifier: MIT

import Foundation
import SceneInput

extension SceneResources {
    /// Published scenes normally flatten the effect's materials directory.
    /// An installed editor keeps them beside the effect's own manifest.
    func waterMap(ripple: Bool) throws -> Texture? {
        let effect = ripple ? "waterripple" : "waterflow"
        let map = ripple ? "effects/waterripplenormal" : "effects/waterflowphase"
        for name in [map, "effects/\(effect)/materials/\(map)"] {
            do { return try image(name) }
            catch SceneInputError.missing { continue }
        }
        if archive.requiresOriginalFields { throw SharedFieldError(path: map) }
        return nil
    }
}

/// Water passes operate in the layer's top-origin texture space. Precompute
/// the common clocks once per draw, independently of the output resolution.
enum SurfaceWater {
    enum FlowStyle { case single, linear, feathered }

    /// The effect manifest kept version 1 across several layouts. Earlier
    /// exports declare the speed control on the fragment stage. The oldest
    /// also used a phase scale of one and only one pair of texture taps.
    /// Inspect only bounded editor annotations, never execute the program.
    static func flowStyle(in archive: SceneArchive) -> FlowStyle {
        guard let data = try? archive.shaderData(at: "shaders/effects/waterflow.frag") else { return .feathered }
        struct Control: Decodable {
            let material: String
            let `default`: Double
        }
        let decoder = JSONDecoder()
        var controls: [String: Double] = [:]
        for line in data.split(separator: UInt8(ascii: "\n")) where line.count <= 1024 {
            guard let annotation = line.firstIndex(of: UInt8(ascii: "{")),
                  let field = try? decoder.decode(Control.self, from: Data(line[annotation...])) else { continue }
            controls[field.material] = field.default
        }
        guard controls["speed"] != nil, controls["strength"] != nil, controls["feather"] == nil,
              let phase = controls["phasescale"] else { return .feathered }
        return phase == 1 ? .single : .linear
    }

    static func flow(into values: inout [SIMD4<Float>], style: FlowStyle = .feathered) {
        let cycle = Double(values[0].y) * Double(values[1].x)
        let softness = Double(values[4].x).clamped(to: 0.0001...0.5)
        guard cycle.isFinite, softness.isFinite else { return }

        // Each pair fades out the sample that is about to wrap. The phase
        // texture crossfades between two such pairs a quarter cycle apart.
        for i in 0...1 {
            let time = cycle + Double(i) * 0.25
            let a = time - floor(time) - 0.5
            let b = a + (a < 0 ? 0.5 : -0.5)
            let k = (0.5 + (abs(a) - 0.25) / softness).clamped(to: 0...1)
            let weight = style == .feathered ? k * k * (3 - 2 * k) : 2 * abs(a)
            values[5 + i] = SIMD4(Float(a), Float(b), Float(weight), style == .single ? 1 : 0)
        }
    }

    static func ripple(into values: inout [SIMD4<Float>]) {
        let time = Double(values[0].y)
        let angle = Double(values[4].x)
        let distance = time * Double(values[5].x) * Double(values[5].x)
        let animation = time * Double(values[1].x) * Double(values[1].x)
        let drift = SIMD2(-sin(angle), cos(angle)) * distance
        let shifts = SIMD4(drift.x + animation, drift.y + animation, drift.x - animation, drift.y - animation)
        values[11] = SIMD4<Float>(shifts)
    }

    static let source = """
    float4 flowPair(texture2d<float> art, float2 p, float2 vector, float3 pair) {
        constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear);
        return mix(art.sample(edge, p + vector * pair.x),
                   art.sample(edge, p + vector * pair.y), pair.z);
    }

    // XY are lateral slopes. Only the base normal supplies the height
    // component, so crossing waves retain their full lateral displacement.
    float3 waterNormal(float2 uv, float2 size, constant float4 *params, texture2d<float> normals) {
        constexpr sampler repeatLinear(coord::normalized, address::repeat, filter::linear);
        float2 top = float2(uv.x, 1 - uv.y);
        if (params[5].y > 0 && !projectSurface(top, params)) return float3(0,0,1);
        float2 period = params[3].x * float2(size.x / size.y, params[6].x);
        float4 coordinates = (top.xyxy * float4(1,1,1.333f,1.333f) + params[11]) * period.xyxy;
        if (!all(isfinite(coordinates))) return float3(0,0,1);
        coordinates.yw = -coordinates.yw;
        float3 slope = normals.sample(repeatLinear,coordinates.xy).rgb * 2 - 1;
        slope.xy += normals.sample(repeatLinear,coordinates.zw).rg * 2 - 1;
        return slope * rsqrt(max(dot(slope,slope), 1e-12f));
    }

    float3 waterHighlight(float2 uv, float2 slope, constant float4 *params) {
        float2 ray = float2(0.5f - uv.x, uv.y - 1);
        ray *= rsqrt(max(dot(ray,ray),1e-12f));
        float exposure = saturate(dot(ray,slope)) * -ray.y;
        return params[10].rgb * (params[9].x * pow(exposure,clamp(params[8].x,0.0f,100.0f)));
    }
    """
}
