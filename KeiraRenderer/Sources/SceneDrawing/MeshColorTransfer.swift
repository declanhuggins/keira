// SPDX-License-Identifier: MIT
import Foundation
import Metal

/// Reflective image meshes need linear lighting inside an otherwise SDR
/// composition. Keep the color conversion on the same queue as the effect
/// that produced the texture, the mesh pass and its display-space composite.
final class MeshColorTransfer {
    private let decode, encode: MTLComputePipelineState

    init?(device: MTLDevice) {
        guard device.supportsFamily(.apple4), device.readWriteTextureSupport == .tier2,
              let library = try? device.makeLibrary(source: Self.source, options: nil),
              let linear = library.makeFunction(name: "meshToLinear"),
              let display = library.makeFunction(name: "meshToDisplay"),
              let decode = try? device.makeComputePipelineState(function: linear),
              let encode = try? device.makeComputePipelineState(function: display) else { return nil }
        self.decode = decode
        self.encode = encode
    }

    func linearize(_ source: MTLTexture, to target: MTLTexture, scale: Double,
                   in buffer: MTLCommandBuffer) -> Bool {
        guard source.pixelFormat == .rgba16Float || source.pixelFormat == .rgba8Unorm,
              source.usage.contains(.shaderRead), target.pixelFormat == .rgba16Float,
              target.usage.contains(.shaderWrite), source !== target,
              scale >= 0.5, scale <= 1,
              Double(target.width) == ceil(Double(source.width) * scale),
              Double(target.height) == ceil(Double(source.height) * scale),
              let encoder = buffer.makeComputeCommandEncoder() else { return false }
        encoder.setComputePipelineState(decode)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(target, index: 1)
        var factor = Float(scale)
        encoder.setBytes(&factor, length: MemoryLayout<Float>.stride, index: 0)
        dispatch(encoder, pipeline: decode, target: target)
        return true
    }

    func display(_ target: MTLTexture, in buffer: MTLCommandBuffer) -> Bool {
        guard target.pixelFormat == .rgba16Float, target.usage.contains([.shaderRead, .shaderWrite]),
              let encoder = buffer.makeComputeCommandEncoder() else { return false }
        encoder.setComputePipelineState(encode)
        encoder.setTexture(target, index: 0)
        dispatch(encoder, pipeline: encode, target: target)
        return true
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState,
                          target: MTLTexture) {
        let rows = min(16, pipeline.maxTotalThreadsPerThreadgroup / 16)
        encoder.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: rows, depth: 1))
        encoder.endEncoding()
    }

    static let conversion = """
    inline float4 displayColor(float4 value) {
        if (value.a > 0.0f) {
            float3 rgb = abs(value.rgb) / value.a;
            float3 converted = select(1.055f * pow(rgb, float3(1.0f / 2.4f)) - 0.055f,
                                      12.92f * rgb, rgb <= 0.0031308f);
            value.rgb = copysign(converted * value.a, value.rgb);
        }
        return value;
    }
    """

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void meshToLinear(texture2d<half, access::sample> source [[texture(0)]],
                             texture2d<half, access::write> target [[texture(1)]],
                             constant float &scale [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
        // CI resizes in the source's encoded color space, before decoding.
        constexpr sampler linear(coord::pixel, address::clamp_to_zero, filter::linear);
        float4 value = float4(source.sample(linear, (float2(p) + 0.5f) / scale));
        if (value.a > 0.0f) {
            float3 rgb = abs(value.rgb) / value.a;
            float3 converted = select(pow((rgb + 0.055f) / 1.055f, float3(2.4f)),
                                      rgb / 12.92f, rgb <= 0.04045f);
            value.rgb = copysign(converted * value.a, value.rgb);
        }
        target.write(half4(value), p);
    }

    \(conversion)
    kernel void meshToDisplay(texture2d<half, access::read_write> target [[texture(0)]],
                              uint2 p [[thread_position_in_grid]]) {
        float4 value = float4(target.read(p));
        value = displayColor(value);
        target.write(half4(value), p);
    }
    """
}
