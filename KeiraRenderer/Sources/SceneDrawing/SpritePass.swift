// SPDX-License-Identifier: MIT
import CoreImage
import Metal

/// A shared frame guard, charged after visibility checks. An authored
/// maximum is not a request to reserve that much storage.
final class ParticleFrameBudget {
    private var births = 65_536
    private var operations = 2_097_152
    private var pixels = 134_217_728.0
    private var runs = 256

    func simulate(_ occupied: Int, work: Int) throws {
        guard occupied >= 0, occupied <= births, work > 0, occupied <= operations / work else {
            throw SceneDrawingError.budget("particle simulation")
        }
        births -= occupied
        operations -= occupied * work
    }

    func draw(area: Double, startsRun: Bool) throws {
        guard area.isFinite, area >= 0, area <= pixels else { throw SceneDrawingError.budget("particle fill") }
        if startsRun {
            guard runs > 0 else { throw SceneDrawingError.budget("particle batches") }
            runs -= 1
        }
        pixels -= area
    }
}

/// Keep the simulation independent of presentation. Batched layers use a
/// single draw per consecutive run of sprites with the same image and blend.
final class SpriteBatch {
    struct Instance {
        let axes: SIMD4<Float>
        let placement: SIMD4<Float>
        let color: SIMD4<Float>
        let tile: SIMD4<Float>
    }
    struct Run {
        let source: CIImage
        let additive: Bool
        let immutable: Bool
        let start: Int
    }

    private(set) var instances = [Instance]()
    private(set) var runs = [Run]()
    static let window = 4096
    private let budget: ParticleFrameBudget
    private var sourcePixels = 0.0
    let bounds: CGRect
    fileprivate var flush: ((SpriteBatch) throws -> MTLTexture)?
    fileprivate var intermediate: MTLTexture?
    fileprivate var firstTexture: CIImage?
    /// Only decoded, unmodified artwork can survive across frames. A
    /// CIImage may also refer to live video or an intermediate render pass.
    var immutableSource: CIImage?

    init(_ bounds: CGRect, budget: ParticleFrameBudget = ParticleFrameBudget()) {
        self.bounds = bounds
        self.budget = budget
    }

    func append(_ image: CIImage, _ matrix: CGAffineTransform, _ tint: Vector,
                _ opacity: Double, _ blend: Blend) throws {
        try appendMote(image, matrix, tint, opacity, blend, .zero)
    }

    /// A zero upper edge selects the ordinary textured sprite. Keep the
    /// soft-mask limits in the two lanes freed by sharing viewport scale.
    func appendMote(_ image: CIImage, _ matrix: CGAffineTransform, _ tint: Vector,
                    _ opacity: Double, _ blend: Blend, _ edges: SIMD2<Float>) throws {
        try appendTile(image, matrix, tint, opacity, blend, page: image, tile: SIMD4(0,0,1,1), edges: edges)
    }

    func appendTile(_ image: CIImage, _ matrix: CGAffineTransform, _ tint: Vector,
                    _ opacity: Double, _ blend: Blend, page: CIImage, tile: SIMD4<Float>,
                    edges: SIMD2<Float> = .zero) throws {
        let add: Bool
        switch blend {
        case .normal: add = false
        case .filter("CIAdditionCompositing"): add = true
        default: throw SceneDrawingError.unsupported("instanced particle blend")
        }
        let overlap = image.extent.applying(matrix).intersection(bounds)
        guard !overlap.isEmpty else { return }
        guard [matrix.a, matrix.b, matrix.c, matrix.d, matrix.tx, matrix.ty].allSatisfy({ abs($0) < 16_777_216 })
        else { throw SceneDrawingError.budget("particle geometry") }
        // Flush only when a new visible sprite is ready to be appended.
        // The caller can always finish the last nonempty window normally.
        var startsRun = runs.last?.source !== page || runs.last?.additive != add
        let area = startsRun || instances.count == Self.window ? page.extent.integral.width * page.extent.integral.height : 0
        if instances.count == Self.window || (startsRun && !runs.isEmpty &&
            sourcePixels + area + bounds.integral.width * bounds.integral.height > 50_331_648) {
            guard let flush else { throw SceneDrawingError.budget("particle window") }
            intermediate = try autoreleasepool { try flush(self) }
            instances.removeAll(keepingCapacity: true)
            runs.removeAll(keepingCapacity: true)
            sourcePixels = 0
            startsRun = true
        }
        if firstTexture == nil { firstTexture = page }
        try budget.draw(area: overlap.integral.width * overlap.integral.height, startsRun: startsRun)
        if startsRun {
            sourcePixels += area
            runs.append(Run(source: page, additive: add, immutable: page === immutableSource, start: instances.count))
        }
        let size = image.extent.size
        let axes = SIMD4(Float(matrix.a * size.width), Float(matrix.b * size.width),
                         Float(matrix.c * size.height), Float(matrix.d * size.height))
        let pos = SIMD4(Float(matrix.tx), Float(matrix.ty), edges.x, edges.y)
        let maxOpacity = edges.y > 0 ? 32.0 : 1.0
        let color = SIMD4(Float(tint.x.clamped(to: 0...32)), Float(tint.y.clamped(to: 0...32)),
                          Float(tint.z.clamped(to: 0...32)), Float(opacity.clamped(to: 0...maxOpacity)))
        instances.append(Instance(axes: axes, placement: pos, color: color, tile: tile))
    }
}

final class SpritePass {
    private let device: MTLDevice
    private let stream: SceneCommands
    private let normal: MTLRenderPipelineState
    private let additive: MTLRenderPipelineState
    private let context: CIContext
    private let space = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    private var uploads = [ObjectIdentifier: (CIImage, MTLTexture)]()
    private(set) var cachedBytes = 0
    private var uploadGeneration = 0

    init(stream: SceneCommands? = nil) throws {
        let stream = try stream ?? SceneCommands()
        self.stream = stream
        let commands = stream.queue, gpu = commands.device
        device = gpu
        context = CIContext(mtlCommandQueue: commands, options: [.workingColorSpace: space, .cacheIntermediates: false])
        let library = try gpu.makeLibrary(source: Self.shader, options: nil)
        let description = MTLRenderPipelineDescriptor()
        description.vertexFunction = library.makeFunction(name: "placeSprite")
        description.fragmentFunction = library.makeFunction(name: "shadeSprite")
        let target = description.colorAttachments[0]!
        target.pixelFormat = .rgba16Float
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        normal = try gpu.makeRenderPipelineState(descriptor: description)
        target.destinationRGBBlendFactor = .one
        additive = try gpu.makeRenderPipelineState(descriptor: description)
    }

    func batch(_ bounds: CGRect, over background: CIImage, normalMap: CIImage?, refraction: Double,
               budget: ParticleFrameBudget) -> SpriteBatch {
        let result = SpriteBatch(bounds, budget: budget)
        result.flush = { [self] page in
            try drawPage(page, over: background, normalMap: normalMap, refraction: refraction)
        }
        return result
    }

    func draw(_ batch: SpriteBatch, over background: CIImage, normalMap: CIImage?, refraction: Double) throws -> CIImage {
        let output: MTLTexture
        if !batch.instances.isEmpty {
            output = try drawPage(batch, over: background, normalMap: normalMap, refraction: refraction)
        } else if let intermediate = batch.intermediate {
            output = intermediate
        } else {
            return background
        }
        guard let image = CIImage(mtlTexture: output, options: [.colorSpace: space]) else {
            throw SceneDrawingError.invalid("particle output")
        }
        return image
    }

    private func drawPage(_ batch: SpriteBatch, over background: CIImage, normalMap: CIImage?,
                          refraction: Double) throws -> MTLTexture {
        if uploadGeneration != stream.generation {
            uploads.removeAll()
            cachedBytes = 0
            uploadGeneration = stream.generation
        }
        let bytes = batch.instances.count * MemoryLayout<SpriteBatch.Instance>.stride
        guard let buffer = device.makeBuffer(bytes: batch.instances, length: bytes, options: .storageModeShared),
              let commands = stream.commandBuffer() else { throw SceneDrawingError.budget("sprite buffers") }
        var sampled = [ObjectIdentifier: MTLTexture]()
        var staged = [(CIImage, MTLTexture)]()
        var stagedBytes = 0
        // Later pages load and blend into the same private attachment.
        // Account for it even when no new background upload is needed.
        var pixels = batch.intermediate.map { $0.width * $0.height } ?? 0
        var reused = pixels
        func upload(_ image: CIImage, copy: Bool = false, immutable: Bool = false) throws -> MTLTexture {
            let key = ObjectIdentifier(image)
            if !copy, let hit = sampled[key] { return hit }
            let rect = image.extent.integral
            guard (1...16384).contains(rect.width), (1...16384).contains(rect.height),
                  rect.width * rect.height <= 33_554_432 else { throw SceneDrawingError.budget("particle texture") }
            pixels += Int(rect.width * rect.height)
            guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("sprite surface memory") }
            if immutable, let (_, texture) = uploads[key] {
                reused += texture.width * texture.height
                sampled[key] = texture
                return texture
            }
            let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                width: Int(rect.width), height: Int(rect.height), mipmapped: false)
            spec.usage = [.shaderRead, .shaderWrite, .renderTarget]
            spec.storageMode = .private
            guard let tex = immutable ? device.makeTexture(descriptor: spec) : stream.temporary(spec) else {
                throw SceneDrawingError.budget("sprite attachment")
            }
            context.render(image, to: tex, commandBuffer: commands, bounds: rect, colorSpace: space)
            if immutable, uploads.count + staged.count < 32,
               tex.allocatedSize <= 32 * 1024 * 1024 - cachedBytes - stagedBytes {
                staged.append((image, tex))
                stagedBytes += tex.allocatedSize
            }
            if !copy { sampled[key] = tex }
            return tex
        }
        let output = try batch.intermediate ?? upload(background, copy: true)
        let textures = try batch.runs.map { try upload($0.source, immutable: $0.immutable) }
        let backdrop = try refraction != 0 ? upload(background) : textures[0]
        let normals = try normalMap.map { try upload($0) } ?? textures[0]
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = output
        descriptor.colorAttachments[0].loadAction = .load
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw SceneDrawingError.invalid("sprite encoder")
        }
        encoder.setFragmentTexture(backdrop, index: 1)
        encoder.setFragmentTexture(normals, index: 2)
        var scale = SIMD2(2 / Float(batch.bounds.width), 2 / Float(batch.bounds.height))
        encoder.setVertexBytes(&scale, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        for (index, run) in batch.runs.enumerated() {
            let end = index + 1 < batch.runs.count ? batch.runs[index + 1].start : batch.instances.count
            var offset = Float(run.source === batch.firstTexture ? refraction : 0)
            encoder.setFragmentBytes(&offset, length: 4, index: 0)
            encoder.setRenderPipelineState(run.additive ? additive : normal)
            encoder.setFragmentTexture(textures[index], index: 0)
            encoder.setVertexBuffer(buffer, offset: run.start * MemoryLayout<SpriteBatch.Instance>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: end - run.start)
        }
        encoder.endEncoding()
        try stream.submit(commands, pixels: pixels - reused)
        for pair in staged { uploads[ObjectIdentifier(pair.0)] = pair }
        cachedBytes += stagedBytes
        return output
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Sprite { float4 axes, pos, color, tile; };
    struct Vertex { float4 pos [[position]]; float2 uv; float4 color; float2 edges [[flat]]; float4 tile [[flat]]; };
    vertex Vertex placeSprite(uint v [[vertex_id]], uint i [[instance_id]], device const Sprite *data [[buffer(0)]],
                              constant float2 &scale [[buffer(1)]]) {
        Sprite s = data[i];
        float2 local = float2(v & 1, v >> 1);
        float2 pixel = s.pos.xy + local.x * s.axes.xy + local.y * s.axes.zw;
        float2 ndc = pixel * scale - 1;
        return {float4(ndc.x,-ndc.y,0,1),mix(s.tile.xy,s.tile.zw,local),s.color,s.pos.zw,s.tile};
    }
    fragment float4 shadeSprite(Vertex v [[stage_in]], texture2d<float> color [[texture(0)]],
                                texture2d<float> scene [[texture(1)]], texture2d<float> normals [[texture(2)]],
                                constant float &strength [[buffer(0)]]) {
        constexpr sampler s(address::clamp_to_edge, filter::linear);
        float2 inset = 0.5 / float2(color.get_width(),color.get_height());
        float4 tex = color.sample(s,clamp(v.uv,v.tile.xy + inset,v.tile.zw - inset));
        // R8 particle sheets encode coverage in their single channel.
        // The grayscale RGB already equals premultiplied white.
        if (v.edges.x < 0) tex.a = tex.r;
        if (v.edges.y > 0) {
            float mask = v.edges.x < v.edges.y ? smoothstep(v.edges.x, v.edges.y, tex.r) : step(v.edges.y, tex.r);
            // The texture gates both the palette and opacity. Premultiply
            // once here for the additive pipeline and retain HDR highlights.
            float coverage = mask * v.color.a;
            return float4(v.color.rgb * mask * coverage, saturate(coverage));
        }
        if (strength != 0) {
            float2 uv = v.pos.xy / float2(scene.get_width(),scene.get_height());
            float2 shift = (normals.sample(s,v.uv).rg * 2 - 1) * strength * 0.015;
            tex.rgb = scene.sample(s,uv+shift).rgb * tex.a;
        }
        return float4(tex.rgb * v.color.rgb, tex.a) * v.color.a;
    }
    """
}
