// SPDX-License-Identifier: MIT
import CoreImage
import Metal

/// The final SDR canvas is opaque and has no remaining layer consumers.
/// Keep the two blur textures at quarter resolution and add back in place.
final class MetalBloom {
    private struct Kernels {
        let extract, blur, add: MTLComputePipelineState

        init?(device: MTLDevice) {
            guard device.supportsFamily(.apple4), device.readWriteTextureSupport == .tier2,
                  let library = try? device.makeLibrary(source: MetalBloom.source, options: nil) else { return nil }
            func pipeline(_ name: String) -> MTLComputePipelineState? {
                guard let function = library.makeFunction(name: name) else { return nil }
                return try? device.makeComputePipelineState(function: function)
            }
            guard let extract = pipeline("highlights"), let blur = pipeline("spread"),
                  let add = pipeline("addGlow") else { return nil }
            self.extract = extract
            self.blur = blur
            self.add = add
        }
    }

    private var attempted = false
    private var kernels: Kernels?
    private var height = 0
    private var taps: [SIMD2<Float>] = []

    /// Integrate the Gaussian over each pixel. One linear sample can pick
    /// up two adjacent weights on either side of the center.
    private static func weights(height: Int) -> [SIMD2<Float>] {
        let sigma = min(14, max(0.5, Double(height) / 160))
        let factor = 1 / (sqrt(2.0) * sigma)
        func weight(_ i: Double) -> Double {
            0.5 * (erf((i + 0.5) * factor) - erf((i - 0.5) * factor))
        }
        var total = weight(0)
        var taps = [SIMD2<Float>(0, Float(total))]
        for i in stride(from: 1, through: Int(ceil(sigma * 3)), by: 2) {
            let a = weight(Double(i)), b = weight(Double(i + 1))
            let sum = a + b
            total += 2 * sum
            taps.append(SIMD2(Float(Double(i) + b / sum), Float(sum)))
        }
        for i in taps.indices { taps[i].y /= Float(total) }
        return taps
    }

    func apply(_ canvas: MTLTexture, stream: SceneCommands, tint: Vector, cutoff: Double) throws -> CIImage? {
        guard canvas.usage.contains([.shaderRead, .shaderWrite]) else { return nil }
        if !attempted {
            attempted = true
            kernels = Kernels(device: canvas.device)
        }
        guard let kernels else { return nil }
        if height != canvas.height {
            height = canvas.height
            taps = Self.weights(height: height)
        }
        // One extra texel around the blur preserves the halo just outside
        // the viewport when upsampling a Gaussian with clamped input.
        let spec = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: (canvas.width + 3) / 4 + 2,
            height: (canvas.height + 3) / 4 + 2, mipmapped: false)
        spec.storageMode = .private
        spec.usage = [.shaderRead, .shaderWrite]
        guard let small = stream.temporary(spec), let temp = stream.temporary(spec),
              let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
              let result = CIImage(mtlTexture: canvas, options: [.colorSpace: space]),
              let buffer = stream.commandBuffer(), let encoder = buffer.makeComputeCommandEncoder()
        else { return nil }
        func pass(_ pipeline: MTLComputePipelineState, _ source: MTLTexture, _ target: MTLTexture,
                  _ parameters: SIMD4<Float>) {
            var values = parameters
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(target, index: 1)
            encoder.setBytes(&values, length: MemoryLayout.size(ofValue: values), index: 0)
            encoder.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
        pass(kernels.extract, canvas, small, SIMD4(Float(tint.x.clamped(to: 0...32)), Float(tint.y.clamped(to: 0...32)),
                                                   Float(tint.z.clamped(to: 0...32)), Float(cutoff)))
        encoder.setBytes(taps, length: taps.count * MemoryLayout<SIMD2<Float>>.stride, index: 1)
        pass(kernels.blur, small, temp, SIMD4(1, 0, Float(taps.count), 0))
        pass(kernels.blur, temp, small, SIMD4(0, 1, Float(taps.count), 0))
        pass(kernels.add, small, canvas, .zero)
        encoder.endEncoding()
        try stream.submit(buffer, pixels: spec.width * spec.height * 2)
        stream.registerCanvas(result, texture: canvas)
        return result
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void highlights(texture2d<half, access::read> canvas [[texture(0)]],
                           texture2d<half, access::write> output [[texture(1)]],
                           constant float4 &params [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
        uint2 limit = uint2(canvas.get_width(), canvas.get_height()) - 1;
        uint2 origin = (clamp(p, uint2(1), limit / 4 + 1) - 1) * 4;
        float3 color = 0;
        for (uint y = 0; y < 4; y++)
            for (uint x = 0; x < 4; x++)
                color += float3(saturate(canvas.read(min(origin + uint2(x, y), limit)).rgb));
        color *= 0.0625f;
        float energy = max(0.0f, max(color.r, max(color.g, color.b)) - params.w);
        float luma = dot(color, float3(0.299f, 0.587f, 0.114f));
        float3 glow = saturate((2 * color - luma) * params.rgb * energy);
        output.write(half4(half3(glow), 1.0h), p);
    }

    kernel void spread(texture2d<half, access::sample> source [[texture(0)]],
                       texture2d<half, access::write> output [[texture(1)]],
                       constant float4 &params [[buffer(0)]], constant float2 *taps [[buffer(1)]],
                       uint2 p [[thread_position_in_grid]]) {
        constexpr sampler tap(coord::pixel, address::clamp_to_edge, filter::linear);
        float2 center = float2(p) + 0.5f;
        float3 sum = float3(source.sample(tap, center).rgb) * taps[0].y;
        for (uint i = 1; i < uint(params.z); i++) {
            float2 delta = params.xy * taps[i].x;
            sum += taps[i].y * (float3(source.sample(tap, center - delta).rgb)
                              + float3(source.sample(tap, center + delta).rgb));
        }
        output.write(half4(half3(sum), 1.0h), p);
    }

    kernel void addGlow(texture2d<half, access::sample> halo [[texture(0)]],
                        texture2d<half, access::read_write> canvas [[texture(1)]],
                        uint2 p [[thread_position_in_grid]]) {
        constexpr sampler tap(coord::pixel, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(p) + 0.5f) * 0.25f + 1.0f;
        half3 base = saturate(canvas.read(p).rgb);
        canvas.write(half4(saturate(base + halo.sample(tap, uv).rgb), 1.0h), p);
    }
    """
}
