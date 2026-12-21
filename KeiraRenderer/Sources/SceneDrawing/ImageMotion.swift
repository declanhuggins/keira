// SPDX-License-Identifier: MIT
import CoreImage
import Metal

/// Fixed material layouts. Only numeric settings and validated scene textures
/// cross this boundary. No project-supplied source enters a Metal compiler.
struct ImageMotion {
    enum Mode: UInt32 { case scroll, sway, flow, layered }
    let mode: Mode
    let pageRatio: SIMD2<Float>
    private let rates: [Track]
    private let amount: Track

    init(_ mode: Mode, settings: Object, bindings: Bindings, base: Texture) throws {
        self.mode = mode
        if let size = base.pageSize {
            pageRatio = SIMD2(Float(size.width / base.first.extent.width),
                              Float(size.height / base.first.extent.height))
        } else {
            pageRatio = .one
        }
        switch mode {
        case .scroll:
            rates = try ["sx", "sy"].map { try bindings.track(settings, $0, .zero) }
        case .sway, .flow:
            rates = [try bindings.track(settings, "speed", .white)]
        case .layered:
            rates = try ["speed0", "speed1", "speed2"].map {
                try bindings.track(settings, $0, Vector(repeating: 0.01))
            }
        }
        amount = try bindings.track(settings, "amount", .white)
    }

    var isStatic: Bool {
        amount.isConstant && rates.allSatisfy { $0.isConstant && $0.at(0).x == 0 }
    }

    func parameters(at time: Double) throws -> SIMD4<Float> {
        let seconds = time.truncatingRemainder(dividingBy: 5 * 86_400)
        var result = SIMD4<Float>(0, 0, 0, Float(amount.at(time).x))
        for (index, rate) in rates.enumerated() {
            let period = mode == .sway ? 2 * Double.pi : 1
            // Apply the padding scale before wrapping. Otherwise the image
            // jumps each time a padded page completes one scroll cycle.
            let scale = mode == .scroll ? Double(pageRatio[index]) : 1
            let phase = (seconds * rate.at(time).x * scale).truncatingRemainder(dividingBy: period)
            result[index] = Float(phase)
        }
        guard result.x.isFinite, result.y.isFinite, result.z.isFinite, result.w.isFinite else {
            throw SceneDrawingError.invalid("image motion controls")
        }
        return result
    }
}

/// A single fixed dispatch avoids the general fragment interpreter's register
/// file and repeated per-pixel timing calculations for full-screen motion.
final class ImageMotionPass {
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let context: CIContext
    private let space: CGColorSpace

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let space = CGColorSpace(name: CGColorSpace.extendedSRGB) else {
            throw SceneDrawingError.unsupported("image motion without Metal")
        }
        self.queue = queue
        self.space = space
        context = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates: false, .workingColorSpace: space])
        let library = try device.makeLibrary(source: Self.source, options: nil)
        guard let fn = library.makeFunction(name: "imageMotion") else {
            throw SceneDrawingError.invalid("image motion pipeline")
        }
        pipeline = try device.makeComputePipelineState(function: fn)
    }

    func apply(_ motion: ImageMotion, time: Double, input: CIImage, sources: [Int: CIImage]) throws -> CIImage {
        let bounds = input.extent.integral
        let expected = motion.mode == .scroll ? 1 : (motion.mode == .layered ? 4 : 2)
        guard sources.count == expected - 1, (1...16_384).contains(bounds.width),
              (1...16_384).contains(bounds.height), bounds.width * bounds.height <= 16_777_216,
              let buffer = queue.makeCommandBuffer() else { throw SceneDrawingError.budget("image motion target") }
        func allocate(_ rect: CGRect, output: Bool) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: output ? .rgba16Float : .rgba8Unorm,
                width: Int(rect.width), height: Int(rect.height), mipmapped: false)
            desc.storageMode = .private
            desc.usage = output ? [.shaderWrite, .shaderRead] : [.renderTarget, .shaderRead, .shaderWrite]
            guard let texture = queue.device.makeTexture(descriptor: desc) else {
                throw SceneDrawingError.budget("image motion texture")
            }
            return texture
        }
        var pixels = 0
        var textures: [MTLTexture] = []
        for i in 0..<expected {
            guard let image = i == 0 ? input : sources[i] else { throw SceneDrawingError.invalid("motion slot") }
            let rect = image.extent.integral
            guard (1...16_384).contains(rect.width), (1...16_384).contains(rect.height) else {
                throw SceneDrawingError.invalid("motion sampler size")
            }
            pixels += Int(rect.width * rect.height)
            guard pixels <= 33_554_432 else { throw SceneDrawingError.budget("motion sampler pixels") }
            let texture = try allocate(rect, output: false)
            context.render(image, to: texture, commandBuffer: buffer, bounds: rect, colorSpace: space)
            textures.append(texture)
        }
        let result = try allocate(bounds, output: true)
        var params = try motion.parameters(at: time)
        var mode = motion.mode.rawValue
        var ratio = motion.pageRatio
        guard let encoder = buffer.makeComputeCommandEncoder() else { throw SceneDrawingError.invalid("motion encoder") }
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&params, length: MemoryLayout.size(ofValue: params), index: 0)
        encoder.setBytes(&mode, length: MemoryLayout.size(ofValue: mode), index: 1)
        encoder.setBytes(&ratio, length: MemoryLayout.size(ofValue: ratio), index: 2)
        for i in 0..<4 { encoder.setTexture(textures[i < expected ? i : 0], index: i) }
        encoder.setTexture(result, index: 4)
        encoder.dispatchThreads(MTLSize(width: result.width, height: result.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        guard buffer.status == .completed, let image = CIImage(mtlTexture: result, options: [.colorSpace: space]) else {
            throw SceneDrawingError.invalid("motion output")
        }
        return image
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    constexpr sampler edge(coord::normalized, filter::linear, address::clamp_to_edge);
    constexpr sampler tile(coord::normalized, filter::linear, address::repeat);

    // Each sample fades out before its displacement restarts. Only the phase
    // wraps. Wrapping the displaced UV would bring the far edge into the image.
    float4 transport(texture2d<float> layer, float2 uv, float2 travel, float time) {
        float phase = fract(2 * time);
        float4 near = layer.sample(edge, uv + travel * phase);
        float4 far = layer.sample(edge, uv + travel * (phase + 1));
        return mix(far, near, phase);
    }

    float4 overlay(float4 under, float4 over) {
        float3 rgb = under.rgb / max(under.a, 1.0e-6f);
        float coverage = max(under.a, over.a);
        return float4((over.rgb + rgb * (1 - over.a)) * coverage, coverage);
    }

    kernel void imageMotion(constant float4 &p [[buffer(0)]], constant uint &mode [[buffer(1)]],
                           constant float2 &ratio [[buffer(2)]],
                           texture2d<float> base [[texture(0)]], texture2d<float> field [[texture(1)]],
                           texture2d<float> middle [[texture(2)]], texture2d<float> front [[texture(3)]],
                           texture2d<float, access::write> dst [[texture(4)]],
                           uint2 pos [[thread_position_in_grid]]) {
        float2 uv = (float2(pos) + 0.5f) / float2(dst.get_width(), dst.get_height());
        float2 units = ratio * float2(1, -1);
        if (mode == 0) {
            dst.write(base.sample(tile, uv + float2(p.x, -p.y)), pos);
            return;
        }
        float4 sample = field.sample(edge, uv);
        float3 mask = sample.rgb / max(sample.a, 1.0e-6f);
        if (mode == 1) {
            float delay = uv.x * 10 / ratio.x + mask.z;
            float4 waves = sin(float4(7, 21, 27, 30) * p.x + delay);
            float2 delta = mask.xy * units * (0.01f * p.w * dot(waves, float4(1)));
            dst.write(base.sample(edge, uv + delta), pos);
            return;
        }
        // Two-channel displacement maps use a neutral midpoint. The legacy
        // single-layer format has a small bias relative to the layered layout.
        float2 center = mode == 2 ? float2(0.506f, 0.482f) : float2(0.5f);
        float2 travel = (mask.xy - center) * units * (0.1f * p.w);
        float4 result = transport(base, uv, travel, p.x);
        if (mode == 3) {
            result = overlay(result, transport(middle, uv, travel, p.y));
            result = overlay(result, transport(front, uv, travel, p.z + 0.3333f));
        }
        dst.write(result, pos);
    }
    """
}
