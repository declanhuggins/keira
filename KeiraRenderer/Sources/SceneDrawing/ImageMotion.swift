// SPDX-License-Identifier: MIT
import CoreImage
import Metal

/// Fixed material layouts. Only numeric settings and validated scene textures
/// cross this boundary. No project-supplied source enters a Metal compiler.
struct ImageMotion {
    enum Mode: UInt32 { case scroll, sway, flow, layered, cloud, tide, pool, links }
    let mode: Mode
    let pageRatio: SIMD2<Float>
    private let rates: [Track]
    private let amount: Track

    init(_ mode: Mode, settings: Object, bindings: Bindings, base: Texture?) throws {
        self.mode = mode
        if let base, let size = base.pageSize {
            pageRatio = SIMD2(Float(size.width / base.first.extent.width),
                              Float(size.height / base.first.extent.height))
        } else {
            pageRatio = .one
        }
        switch mode {
        case .scroll:
            rates = try ["sx", "sy"].map { try bindings.track(settings, $0, .zero) }
        case .sway, .flow, .cloud, .tide, .pool, .links:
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
            let period = mode == .links ? 86_400 : mode == .sway ? 2 * Double.pi : 1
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
        let expected: Int
        switch motion.mode {
        case .scroll, .links: expected = 1
        case .sway, .flow, .cloud: expected = 2
        case .layered, .tide, .pool: expected = 4
        }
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
        // Ray traversal costs more than a texture lookup. Cap its work
        // independently of the display size and upscale the generated image.
        let scale = motion.mode == .links ? min(1, 512 / max(bounds.width, bounds.height)) : 1
        let output = CGRect(x: 0, y: 0, width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
        let result = try allocate(output, output: true)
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
        if scale < 1 {
            return image.transformed(by: CGAffineTransform(scaleX: bounds.width / output.width,
                                                           y: bounds.height / output.height))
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

    // Two perpendicular stadium-shaped wire loops alternate along
    // each chain. Fold the ray into one cell before measuring distance.
    float linkDistance(float3 point) {
        float3 cell = fract(point) - 0.5f;
        float2 z = abs(float2(cell.z, 0.5f - abs(cell.z)));
        float2 ends = max(z - 0.17f, 0.0f);
        float2 radius = sqrt(cell.xy * cell.xy + ends * ends) - 0.12f;
        float2 d2 = radius * radius + cell.yx * cell.yx;
        return sqrt(min(d2.x, d2.y)) - 0.05f;
    }

    float4 links(float2 screen, float time) {
        float3 ray = normalize(float3(screen, 1));
        float3 drift = float3(-0.08f * cos(time), 0.08f * sin(time), time * 0.5f - 3);
        float travel = 0;
        float3 hit = 0;
        int steps = 0;
        for (; steps < 80 && travel < 30; ++steps) {
            float angle = travel * 0.2f;
            float2 axis = float2(cos(angle), sin(angle));
            float2 xy = ray.xy * travel;
            hit = drift + float3(xy.x * axis + xy.y * float2(-axis.y, axis.x), travel * ray.z);
            hit.y += 0.05f * sin(4 * angle);
            float gap = linkDistance(hit);
            if (gap <= 0.001f) break;
            travel += gap;
        }
        float light = 1;
        float offset = 0.01f;
        for (int i = 0; i < 12 && offset < 1; ++i) {
            float gap = linkDistance(hit + float3(0.867f, 0.494f, 0.068f) * offset);
            light = min(light, saturate(8 * gap / offset));
            offset += clamp(gap, 0.02f, 0.1f);
        }
        float2 palette = float2(0.526f, 0) + float2(0.561f, 0.133f) *
                         cos(float2(0.74f, 0.76f) + float(steps) * float2(0.0213f, 0.0105f));
        float shade = (0.9f + 0.53f * light) * saturate(1 - 2 * dot(screen, screen));
        return float4(saturate(palette.x * shade), 0, saturate(palette.y * shade), 1);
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
        if (mode == 7) {
            float2 screen = (uv - 0.5f) * float2(float(dst.get_width()) / dst.get_height(), -1);
            dst.write(links(screen, p.x), pos);
            return;
        }
        if (mode >= 4) {
            // Project the full-canvas geography map into the three local
            // artwork rectangles. All displacements fade out at the mask.
            float phase = 6.2831853f * p.x;
            // The input may already be downsampled to display resolution.
            // Offsets and displacements are in the artist's canvas units.
            float2 size = mode == 4 ? float2(3840, 1112) :
                          mode == 5 ? float2(2980, 1108) : float2(2600, 1104);
            float2 point = uv * size;
            float2 offset = mode == 4 ? float2(0) : float2(mode == 5 ? 0 : 1240, 2160 - size.y);
            float3 region = field.sample(edge, (point + offset) / float2(3840, 2160)).rgb;
            if (mode == 4) {
                float2 breeze = float2(13 * sin(phase + uv.y * 3), 3 * sin(2 * phase + uv.x * 5));
                dst.write(base.sample(edge, uv + breeze * region.b * p.w / size), pos);
                return;
            }
            float2 rippleUV = point / 1024 + float2(2, -1) * p.x;
            float2 ripple = (mode == 5 ? middle.sample(tile, rippleUV) : front.sample(tile, rippleUV)).rg - 0.5f;
            float4 ink = base.sample(edge, uv);
            if (mode == 5) {
                float cover = front.sample(edge, uv).a;
                float weight = region.r * (1 - cover) * p.w;
                float swell = sin(uv.y * 73 + phase * 7 + 3 * sin(uv.x * 11 + phase));
                float2 delta = float2(6 * ripple.x, 2 * swell + 8 * ripple.y) * weight;
                float4 water = base.sample(edge, uv + delta / size);
                ink.rgb = water.rgb * ink.a / max(water.a, 1.0e-6f);
            } else {
                float4 reflection = middle.sample(edge, uv + ripple * 0.012f);
                ink.rgb = mix(ink.rgb, reflection.rgb * ink.a, saturate(region.g * p.w * 0.32f));
            }
            dst.write(ink, pos);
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
