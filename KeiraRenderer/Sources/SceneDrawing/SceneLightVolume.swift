// SPDX-License-Identifier: MIT

import CoreImage
import Metal

/// Flat scenes have one visible interval in front of the artwork. Integrate
/// that interval once, even over unlit layers or gaps between image meshes.
struct SceneLightVolume {
    private let pipeline: MTLComputePipelineState

    init(stream: SceneCommands) throws {
        let device = stream.queue.device
        let library = try device.makeLibrary(source: Self.source, options: nil)
        guard let function = library.makeFunction(name: "scatterLights") else {
            throw SceneDrawingError.invalid("volume shader")
        }
        pipeline = try device.makeComputePipelineState(function: function)
    }

    /// At most 16 million light/pixel pairs, eight samples per visible ray.
    /// Large volumes vary smoothly enough to interpolate a smaller texture.
    func apply(_ lights: [MeshLight], over canvas: CIImage, stream: SceneCommands,
               reserve: (CGRect, Int) throws -> Void) throws -> CIImage {
        let bounds = canvas.extent
        guard !lights.isEmpty, lights.count <= 16, bounds.origin == .zero,
              bounds.width > 0, bounds.height > 0 else { throw SceneDrawingError.invalid("light volume") }
        let scale = min(1, 2048 / max(bounds.width, bounds.height),
                        sqrt(16_777_216 / (bounds.width * bounds.height * CGFloat(lights.count))))
        let width = max(1, Int(bounds.width * scale))
        let height = max(1, Int(bounds.height * scale))
        try reserve(CGRect(x: 0, y: 0, width: width, height: height), 1)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
            width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = stream.temporary(descriptor),
              var glow = CIImage(mtlTexture: texture, options: [.colorSpace: NSNull()]),
              let buffer = stream.commandBuffer(), let encoder = buffer.makeComputeCommandEncoder() else {
            throw SceneDrawingError.budget("framebuffer memory")
        }
        let transform = CGAffineTransform(scaleX: bounds.width / CGFloat(width), y: bounds.height / CGFloat(height))
        var parameters = SIMD4(Float(transform.a), Float(transform.d), Float(lights.count), 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&parameters, length: MemoryLayout.size(ofValue: parameters), index: 0)
        lights.withUnsafeBytes { values in
            encoder.setBytes(values.baseAddress!, length: values.count, index: 1)
        }
        encoder.dispatchThreadgroups(MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        try stream.submit(buffer, pixels: width * height)
        if !transform.isIdentity {
            glow = glow.clampedToExtent().transformed(by: transform).cropped(to: bounds)
        }
        // Both inputs are opaque. Restore coverage without scaling down RGB.
        return glow.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: canvas])
            .tint(.white * 2, alpha: 0.5)
    }

    // Shared with perspective meshes so the direct and scattered spot
    // footprints use the same ordered cone angles and hard-edge behavior.
    static let shader = """
    struct Light { float4 positionKind, colorRange, directionCone, effects, falloffAndScale; };

    float lightCone(Light light, float3 direction) {
        float cutoff = light.directionCone.w;
        float alignment = dot(direction, light.directionCone.xyz);
        return light.effects.w > cutoff ? smoothstep(cutoff, light.effects.w, alignment)
                                        : step(cutoff, alignment);
    }

    float3 lightVolume(Light light, float3 delta, float3 ray, float limit) {
        float radius = light.colorRange.w;
        float projection = dot(delta, ray);
        float3 radial = delta - ray * projection;
        float chord2 = radius * radius - dot(radial, radial);
        if (chord2 <= 0) return 0;
        float chord = sqrt(chord2);
        float start = max(0.0f, projection - chord);
        float finish = min(projection + chord, limit);
        if (finish <= start) return 0;
        float stride = (finish - start) / 8;
        float scatter = 0;
        for (int s = 0; s < 8; ++s) {
            float3 sampleDir = delta - ray * (start + (s + 0.5f) * stride);
            float d = max(0.0001f, length(sampleDir));
            float attenuation = saturate(1 - d / radius);
            float cone = light.positionKind.w == 2 ? lightCone(light, sampleDir / d) : 1;
            if (attenuation > 0) scatter += cone * pow(attenuation, light.falloffAndScale.x);
        }
        return light.colorRange.rgb * (scatter * stride * light.effects.y / radius);
    }
    """

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    \(shader)
    kernel void scatterLights(texture2d<half, access::write> output [[texture(0)]],
                              constant float4 &parameters [[buffer(0)]],
                              constant Light *lights [[buffer(1)]], uint2 p [[thread_position_in_grid]]) {
        if (p.x >= output.get_width() || p.y >= output.get_height()) return;
        float3 point = float3((float2(p) + 0.5f) * parameters.xy, 0);
        float3 sum = 0;
        for (int i = 0; i < int(parameters.z); ++i) {
            Light light = lights[i];
            float3 delta = light.positionKind.xyz - point;
            delta.xy *= light.falloffAndScale.yz;
            sum += lightVolume(light, delta, float3(0,0,1), delta.z + light.colorRange.w);
        }
        output.write(half4(half3(clamp(sum, 0.0f, 64.0f)), 1), p);
    }
    """
}
