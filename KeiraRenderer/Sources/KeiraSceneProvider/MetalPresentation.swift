// SPDX-License-Identifier: MIT
import Foundation
import Metal

/// Present an encoded, premultiplied SDR canvas over black. Input row zero
/// is at the bottom, while the display texture stores the top row first.
final class MetalPresentation {
    private let copy: MTLComputePipelineState
    private let scale: MTLComputePipelineState
    private let tripleScale: MTLComputePipelineState
    private let tileScale: MTLComputePipelineState
    private let doubleScale: MTLComputePipelineState
    private var tables: Tables?

    init?(device: MTLDevice) {
        guard device.supportsFamily(.apple4),
              let library = try? device.makeLibrary(source: Self.source, options: nil),
              let native = library.makeFunction(name: "copyCanvas"),
              let scaled = library.makeFunction(name: "scaleCanvas"),
              let triple = library.makeFunction(name: "scaleTile3"),
              let tiled = library.makeFunction(name: "scaleTile4"),
              let doubled = library.makeFunction(name: "doubleCanvas"),
              let copy = try? device.makeComputePipelineState(function: native),
              let scale = try? device.makeComputePipelineState(function: scaled),
              let tripleScale = try? device.makeComputePipelineState(function: triple),
              let tileScale = try? device.makeComputePipelineState(function: tiled),
              let doubleScale = try? device.makeComputePipelineState(function: doubled) else { return nil }
        self.copy = copy
        self.scale = scale
        self.tripleScale = tripleScale
        self.tileScale = tileScale
        self.doubleScale = doubleScale
    }

    /// A failed setup leaves the command buffer available for the CI fallback.
    func encode(input: MTLTexture, output: MTLTexture, buffer: MTLCommandBuffer) -> Bool {
        guard input.pixelFormat == .rgba16Float, output.pixelFormat == .bgra8Unorm,
              input.textureType == .type2D, output.textureType == .type2D,
              input.usage.contains(.shaderRead), output.usage.contains(.shaderWrite),
              input.width <= output.width, input.height <= output.height else { return false }
        let native = input.width == output.width && input.height == output.height
        let doubled = input.width * 2 == output.width && input.height * 2 == output.height
        let tile = min(4, 1 + min(output.width / input.width, output.height / input.height))
        let tiled = tile >= 3 && !doubled
        let needsTables = !native && !doubled
        if needsTables, tables?.matches(input: input, output: output) != true {
            guard let next = Tables(input: input, output: output, tiled: tiled) else { return false }
            tables = next
        }
        guard let encoder = buffer.makeComputeCommandEncoder() else { return false }
        let pipeline = native ? copy : (doubled ? doubleScale : tile == 4 ? tileScale : tiled ? tripleScale : scale)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        encoder.setTexture(output, index: 1)
        if needsTables, let tables {
            encoder.setBuffer(tables.x, offset: 0, index: 0)
            encoder.setBuffer(tables.y, offset: 0, index: 1)
        }
        let grid = doubled ? input : output
        let width = tiled ? (output.width + tile - 1) / tile : grid.width
        let height = tiled ? (output.height + tile - 1) / tile : grid.height
        let rows = min(16, pipeline.maxTotalThreadsPerThreadgroup / 16)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: rows, depth: 1))
        encoder.endEncoding()
        return true
    }

    private struct Tables {
        let width, height, outputWidth, outputHeight: Int
        let x, y: MTLBuffer

        init?(input: MTLTexture, output: MTLTexture, tiled: Bool) {
            width = input.width
            height = input.height
            outputWidth = output.width
            outputHeight = output.height
            guard let x = Self.axis(output.device, input: width, output: outputWidth, flipped: false),
                  let y = Self.axis(output.device, input: height, output: outputHeight, flipped: !tiled)
            else { return nil }
            self.x = x
            self.y = y
        }

        func matches(input: MTLTexture, output: MTLTexture) -> Bool {
            input.width == width && input.height == height &&
                output.width == outputWidth && output.height == outputHeight
        }

        private struct Sample {
            let positions: SIMD4<Float>
            let weights: SIMD4<Float>
        }

        /// Gather two pairs of adjacent pixels per axis. Precompute both
        /// normalized coordinates and Lanczos2 weights for the display size.
        private static func axis(_ device: MTLDevice, input: Int, output: Int, flipped: Bool) -> MTLBuffer? {
            func lanczos(_ x: Double) -> Float {
                if x == 0 { return 1 }
                if abs(x) >= 2 { return 0 }
                let t = x * .pi
                return Float(2 * sin(t) * sin(0.5 * t) / (t * t))
            }
            var samples: [Sample] = []
            samples.reserveCapacity(output)
            for i in 0..<output {
                let center = (Double(flipped ? output - 1 - i : i) + 0.5) * Double(input) / Double(output) - 0.5
                let start = floor(center)
                let phase = center - start
                let table = SIMD4<Float>(Float(start) / Float(input), Float(start + 2) / Float(input),
                                         Float(start), 0)
                let weights = SIMD4(lanczos(phase + 1), lanczos(phase), lanczos(phase - 1), lanczos(phase - 2))
                samples.append(Sample(positions: table, weights: weights / weights.sum()))
            }
            return device.makeBuffer(bytes: samples, length: samples.count * MemoryLayout<Sample>.stride,
                                     options: .storageModeShared)
        }
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Sample { float4 positions; float4 weights; };

    kernel void copyCanvas(texture2d<half, access::read> source [[texture(0)]],
                           texture2d<half, access::write> target [[texture(1)]],
                           uint2 p [[thread_position_in_grid]]) {
        half3 rgb = source.read(uint2(p.x, source.get_height() - 1 - p.y)).rgb;
        target.write(half4(rgb, 1.0h), p);
    }

    // At exactly 2x, the paired output centers straddle each input pixel
    // by a quarter texel. The second phase reverses the first phase's
    // normalized Lanczos2 weights. Share the 5x5 footprint across a 2x2 quad.
    kernel void doubleCanvas(texture2d<half, access::read> source [[texture(0)]],
                             texture2d<half, access::write> target [[texture(1)]],
                             uint2 p [[thread_position_in_grid]]) {
        const int2 high = int2(source.get_width() - 1, source.get_height() - 1);
        const int2 center = int2(p.x, high.y - int(p.y));
        const float4 w = float4(-0.01772666, 0.23300019, 0.86860654, -0.08388007);
        float3 left[5], right[5];
        #pragma clang loop unroll(full)
        for (int row = 0; row < 5; ++row) {
            float3 v[5];
            #pragma clang loop unroll(full)
            for (int i = 0; i < 5; ++i) {
                int2 a = clamp(center + int2(i - 2, 2 - row), int2(0), high);
                v[i] = float3(saturate(source.read(uint2(a)).rgb));
            }
            left[row]  = v[0]*w.x + v[1]*w.y + v[2]*w.z + v[3]*w.w;
            right[row] = v[1]*w.w + v[2]*w.z + v[3]*w.y + v[4]*w.x;
        }
        float3 tl = left[0]*w.x + left[1]*w.y + left[2]*w.z + left[3]*w.w;
        float3 tr = right[0]*w.x + right[1]*w.y + right[2]*w.z + right[3]*w.w;
        float3 bl = left[1]*w.w + left[2]*w.z + left[3]*w.y + left[4]*w.x;
        float3 br = right[1]*w.w + right[2]*w.z + right[3]*w.y + right[4]*w.x;
        target.write(half4(half3(tl), 1.0h), p * 2);
        target.write(half4(half3(tr), 1.0h), p * 2 + uint2(1, 0));
        target.write(half4(half3(bl), 1.0h), p * 2 + uint2(0, 1));
        target.write(half4(half3(br), 1.0h), p * 2 + 1);
    }

    // N adjacent output centers span at most one input interval when
    // magnifying by at least N-1. Both variants share the same 5x5 texels.
    template <uint N>
    inline void scaleTile(texture2d<half, access::read> source, texture2d<half, access::write> target,
                          device const Sample *horizontal, device const Sample *vertical, uint2 tile) {
        uint2 p = tile * N;
        uint2 last(target.get_width() - 1, target.get_height() - 1);
        int2 high(source.get_width() - 1, source.get_height() - 1);
        int2 first(horizontal[p.x].positions.z, vertical[p.y].positions.z);
        half4 wx[N], wy[N];
        half2 ends[N];
        #pragma clang loop unroll(full)
        for (uint i = 0; i < N; ++i) {
            Sample x = horizontal[min(p.x + i, last.x)];
            Sample y = vertical[min(p.y + i, last.y)];
            bool right = x.positions.z > first.x, up = y.positions.z > first.y;
            wx[i] = half4(right ? float4(0, x.weights.xyz) : x.weights);
            wy[i] = half4(up ? float4(0, y.weights.xyz) : y.weights);
            ends[i] = half2(right ? x.weights.w : 0, up ? y.weights.w : 0);
        }
        half3 rows[5][N];
        #pragma clang loop unroll(full)
        for (int j = 0; j < 5; ++j) {
            half3 v[5];
            #pragma clang loop unroll(full)
            for (int k = 0; k < 5; ++k) {
                int2 q = clamp(first + int2(k, j) - 1, int2(0), high);
                v[k] = saturate(source.read(uint2(q)).rgb);
            }
            #pragma clang loop unroll(full)
            for (int i = 0; i < N; ++i) {
                half4 w = wx[i];
                rows[j][i] = v[0]*w.x + v[1]*w.y + v[2]*w.z + v[3]*w.w + v[4]*ends[i].x;
            }
        }
        #pragma clang loop unroll(full)
        for (uint j = 0; j < N; ++j) {
            half4 w = wy[j];
            #pragma clang loop unroll(full)
            for (uint i = 0; i < N; ++i) {
                half3 rgb = rows[0][i]*w.x + rows[1][i]*w.y + rows[2][i]*w.z + rows[3][i]*w.w + rows[4][i]*ends[j].y;
                uint2 q = p + uint2(i, j);
                if (all(q <= last)) target.write(half4(rgb, 1.0h), uint2(q.x, last.y - q.y));
            }
        }
    }

    kernel void scaleTile3(texture2d<half, access::read> source [[texture(0)]],
                          texture2d<half, access::write> target [[texture(1)]],
                          device const Sample *horizontal [[buffer(0)]],
                          device const Sample *vertical [[buffer(1)]],
                          uint2 tile [[thread_position_in_grid]]) {
        scaleTile<3>(source, target, horizontal, vertical, tile);
    }

    kernel void scaleTile4(texture2d<half, access::read> source [[texture(0)]],
                          texture2d<half, access::write> target [[texture(1)]],
                          device const Sample *horizontal [[buffer(0)]],
                          device const Sample *vertical [[buffer(1)]],
                          uint2 tile [[thread_position_in_grid]]) {
        scaleTile<4>(source, target, horizontal, vertical, tile);
    }

    kernel void scaleCanvas(texture2d<half, access::sample> source [[texture(0)]],
                            texture2d<half, access::write> target [[texture(1)]],
                            device const Sample *horizontal [[buffer(0)]],
                            device const Sample *vertical [[buffer(1)]],
                            uint2 p [[thread_position_in_grid]]) {
        constexpr sampler tap(coord::normalized, address::clamp_to_edge, filter::nearest);
        const Sample x = horizontal[p.x], y = vertical[p.y];
        float3 rgb = 0;
        // Match CI's SDR conversion by clipping each texel before filtering.
        // A hardware-linear blend first would leak overbright values into edges.
        for (uint row = 0; row < 4; row += 2) {
            for (uint col = 0; col < 4; col += 2) {
                float2 uv = float2(x.positions[col / 2], y.positions[row / 2]);
                float4 weights = float4(x.weights[col], x.weights[col+1], x.weights[col+1], x.weights[col]) *
                                 float4(y.weights[row+1], y.weights[row+1], y.weights[row], y.weights[row]);
                rgb.r += dot(weights, float4(saturate(source.gather(tap, uv, int2(0), component::x))));
                rgb.g += dot(weights, float4(saturate(source.gather(tap, uv, int2(0), component::y))));
                rgb.b += dot(weights, float4(saturate(source.gather(tap, uv, int2(0), component::z))));
            }
        }
        target.write(half4(half3(rgb), 1.0h), p);
    }
    """
}
