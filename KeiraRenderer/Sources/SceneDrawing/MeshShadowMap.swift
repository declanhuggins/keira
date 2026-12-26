// SPDX-License-Identifier: MIT

import Metal
import simd

/// Fit a single directional shadow map to one depth batch. Orthogonal light
/// coordinates use the same unshifted positions as the lighting calculation.
struct MeshShadowMap {
    let clip: simd_float4x4
    let side: Int
    let bias: Float

    struct Bounds {
        let lower, upper: SIMD3<Float>
        init(_ mesh: SceneMesh) { lower = mesh.lower; upper = mesh.upper }
    }

    init?(draws: [MeshDraw], bounds: [Bounds?], light: MeshLight, size: CGSize) {
        let direction = light.directionAndCone
        let axis = -SIMD3(direction.x / light.falloffAndScale.y, direction.y / light.falloffAndScale.z, direction.z)
        guard simd_length_squared(axis) > 0.0001, light.positionAndKind.w == 0 else { return nil }
        let z = simd_normalize(axis)
        let up = abs(z.y) < 0.95 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
        let x = simd_normalize(simd_cross(up, z)), y = simd_cross(z, x)
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        var visited = Set<Int>()
        for draw in draws where draw.isShadowCaster && visited.insert(draw.index).inserted {
            guard bounds.indices.contains(draw.index), let box = bounds[draw.index] else { return nil }
            let shift = SIMD3(Float(draw.cameraShift.x), Float(draw.cameraShift.y), 0)
            func include(_ point: SIMD4<Float>) {
                let p = draw.transform * point
                let v = SIMD3(p.x, p.y, p.z) - shift
                let value = SIMD3(simd_dot(x, v), simd_dot(y, v), simd_dot(z, v))
                low = simd_min(low, value)
                high = simd_max(high, value)
            }
            if let pose = draw.posedVertices {
                for vertex in pose { include(vertex.position) }
            } else {
                for i in 0..<8 {
                    include(SIMD4(i & 1 == 0 ? box.lower.x : box.upper.x,
                                  i & 2 == 0 ? box.lower.y : box.upper.y,
                                  i & 4 == 0 ? box.lower.z : box.upper.z, 1))
                }
            }
        }
        guard all(abs(low) .< 1e12), all(abs(high) .< 1e12) else { return nil }
        let extent = high - low
        let span = max(extent.x, extent.y)
        guard span > 1e-6 else { return nil }
        // Keep a two-texel guard on both sides of the fitted region. Snap
        // the center so subpixel camera movement does not move the sample grid.
        let resolution = max(128, min(1024, Int(max(size.width, size.height))))
        let texel = span / Float(resolution - 4)
        let center = (low + high) * 0.5
        let depth = max(extent.z, span * 0.1)
        let scale = 2 / (texel * Float(resolution))
        func row(_ axis: SIMD3<Float>, _ position: Float) -> SIMD4<Float> {
            SIMD4(axis * scale, -(position / texel).rounded() * texel * scale)
        }
        clip = simd_float4x4(rows: [row(x, center.x), row(y, center.y),
                                    SIMD4(z * (0.9 / depth), 0.5 - center.z * (0.9 / depth)), SIMD4(0, 0, 0, 1)])
        side = resolution
        bias = max(0.0006, 0.55 * texel / depth)
    }

    static func pipeline(_ device: MTLDevice, _ library: MTLLibrary) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "shadowVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "shadowFragment")
        let depth = descriptor.colorAttachments[0]!
        depth.pixelFormat = .r16Float
        // Nearest occupied depth wins, independently of triangle order.
        depth.isBlendingEnabled = true
        depth.rgbBlendOperation = .min
        depth.sourceRGBBlendFactor = .one
        depth.destinationRGBBlendFactor = .one
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static let shader = """
    struct ShadowVertex {
        float4 clip [[position]];
        float2 uv;
        float coverage;
    };
    vertex ShadowVertex shadowVertex(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                                     constant Params &p [[buffer(1)]]) {
        Vertex v = vertices[id];
        float4 world = p.model * v.point;
        world.xy -= p.projection.xy;
        return { p.shadowClip * world, v.uv.xy, 1 - v.normal.w };
    }

    fragment half shadowFragment(ShadowVertex f [[stage_in]], constant Params &p [[buffer(0)]],
                                 texture2d<float> albedo [[texture(0)]]) {
        constexpr sampler clamped(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler tiled(coord::normalized, address::repeat, filter::linear);
        float alpha = p.maps.w > 0 ? albedo.sample(tiled, f.uv).a : albedo.sample(clamped, f.uv).a;
        if (f.coverage * (p.maps.y > 0 ? 1 : alpha) < 0.5f) discard_fragment();
        return half(f.clip.z);
    }

    float shadowVisibility(texture2d<float> depths, float3 world, float cosine, constant Params &p) {
        float3 sample = (p.shadowClip * float4(world, 1)).xyz;
        float2 uv = sample.xy * float2(0.5f, -0.5f) + 0.5f;
        if (any(uv < 0) || any(uv > 1) || sample.z <= 0) return 1;
        constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
        float slope = sqrt(saturate(1 - cosine * cosine)) / max(cosine, 0.1f);
        float bias = p.shadowInfo.w * (1 + 3 * slope);
        float covered = 0;
        for (int y = -1; y <= 1; ++y) for (int x = -1; x <= 1; ++x) {
            float stored = depths.sample(point, uv + float2(x, y) * p.shadowInfo.z, level(0)).r;
            if (stored < 1 && stored + bias < sample.z) covered += 1;
        }
        return 1 - covered * (p.shadowInfo.y / 9);
    }
    """
}

extension MeshDraw {
    var isShadowCaster: Bool { castsShadow && !additive && program == nil }
}
