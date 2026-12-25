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
        /// Offset to the next equal-sized atlas cell, blend weight and safe mip limit.
        let transition: SIMD4<Float>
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
    private let clip: SIMD4<Double>
    var bursts: ParticleBursts?
    fileprivate var flush: ((SpriteBatch) throws -> MTLTexture)?
    fileprivate var intermediate: MTLTexture?
    fileprivate var firstTexture: CIImage?
    /// Only decoded, unmodified artwork can survive across frames. A
    /// CIImage may also refer to live video or an intermediate render pass.
    var immutableSource: CIImage?
    var clampRefraction = false
    var decodedSource: CIImage?

    init(_ bounds: CGRect, budget: ParticleFrameBudget = ParticleFrameBudget()) {
        self.bounds = bounds
        clip = SIMD4(bounds.minX, bounds.minY, bounds.maxX, bounds.maxY)
        self.budget = budget
    }

    /// A large burst shares its atlas, blend and geometry across every
    /// launch, including particles continuing onto the next batch window.
    struct Source {
        let page: CIImage
        let additive: Bool
        let origin, size, center: SIMD2<Double>

        init(_ page: CIImage, extent: CGRect, blend: Blend) throws {
            self.page = page
            switch blend {
            case .normal: additive = false
            case .filter("CIAdditionCompositing"): additive = true
            default: throw SceneDrawingError.unsupported("instanced particle blend")
            }
            origin = SIMD2(extent.minX, extent.minY)
            size = SIMD2(extent.width, extent.height)
            center = SIMD2(extent.midX, extent.midY)
        }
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
                    edges: SIMD2<Float> = .zero, transition: SIMD4<Float> = .zero) throws {
        let source = try Source(page, extent: image.extent, blend: blend)
        _ = try append(source, matrix, tint, opacity, tile: tile, edges: edges, transition: transition)
    }

    /// The emitter knows the source extent for the entire run. Clip once
    /// here and charge the same integral overlap to the shared budget.
    func appendSprite(_ image: CIImage, _ extent: CGRect, _ matrix: CGAffineTransform,
                      _ tint: Vector, _ opacity: Double, _ blend: Blend, page atlas: CIImage? = nil,
                      tile: SIMD4<Float> = SIMD4(0, 0, 1, 1), edges: SIMD2<Float> = .zero) throws -> Bool {
        let source = try Source(atlas ?? image, extent: extent, blend: blend)
        return try append(source, matrix, tint, opacity, tile: tile, edges: edges)
    }

    /// Trail sections share their two end vertices with the following
    /// section. Store the change in edge vector in the unused mask lanes.
    /// A negative U distinguishes this layout from any valid atlas rect.
    func appendRibbon(_ source: Source, from: SIMD2<Double>, to: SIMD2<Double>,
                      startEdge: SIMD2<Double>, endEdge: SIMD2<Double>, range: ClosedRange<Float>,
                      tint: Vector, opacity: Double) throws -> Bool {
        let corner = from - startEdge * 0.5
        let side = to - endEdge * 0.5 - corner
        let matrix = CGAffineTransform(a: startEdge.x / source.size.x, b: startEdge.y / source.size.x,
                                       c: side.x / source.size.y, d: side.y / source.size.y,
                                       tx: corner.x, ty: corner.y)
        return try append(source, matrix, tint, opacity, tile: SIMD4(-1, range.lowerBound, 1, range.upperBound),
                          endDelta: endEdge - startEdge)
    }

    func append(_ source: Source, _ matrix: CGAffineTransform, _ tint: Vector,
                _ opacity: Double, tile: SIMD4<Float> = SIMD4(0, 0, 1, 1), edges: SIMD2<Float> = .zero,
                endDelta: SIMD2<Double>? = nil, transition: SIMD4<Float> = .zero) throws -> Bool {
        // Vertex placement uses logical dimensions, while the texture
        // sampler reads normalized UVs. Avoid expanding a decoded mip into
        // a full sheet just to shrink it again for a small particle.
        let immutable = source.page === immutableSource
        let page = immutable ? (decodedSource ?? source.page) : source.page
        let add = source.additive
        let width = source.size.x, height = source.size.y
        let x0 = matrix.tx + matrix.a * source.origin.x + matrix.c * source.origin.y
        let y0 = matrix.ty + matrix.b * source.origin.x + matrix.d * source.origin.y
        let ax = matrix.a * width, ay = matrix.b * width
        let bx = matrix.c * height, by = matrix.d * height
        let right, left, top, bottom: Double
        if let delta = endDelta {
            guard abs(delta.x) < 16_777_216, abs(delta.y) < 16_777_216 else {
                throw SceneDrawingError.budget("ribbon geometry")
            }
            let x = SIMD4(0, ax, bx, ax + bx + delta.x) + matrix.tx
            let y = SIMD4(0, ay, by, ay + by + delta.y) + matrix.ty
            right = min(clip.z, x.max())
            left = max(clip.x, x.min())
            top = min(clip.w, y.max())
            bottom = max(clip.y, y.min())
        } else {
            right = min(clip.z, x0 + max(0, ax) + max(0, bx))
            left = max(clip.x, x0 + min(0, ax) + min(0, bx))
            top = min(clip.w, y0 + max(0, ay) + max(0, by))
            bottom = max(clip.y, y0 + min(0, ay) + min(0, by))
        }
        guard right > left, top > bottom else { return false }
        guard abs(ax) + abs(bx) < 16_777_216, abs(ay) + abs(by) < 16_777_216 else {
            throw SceneDrawingError.budget("particle coverage")
        }
        guard abs(matrix.a) < 16_777_216, abs(matrix.b) < 16_777_216,
              abs(matrix.c) < 16_777_216, abs(matrix.d) < 16_777_216,
              abs(matrix.tx) < 16_777_216, abs(matrix.ty) < 16_777_216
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
        let fill = (ceil(right) - floor(left)) * (ceil(top) - floor(bottom))
        try budget.draw(area: fill, startsRun: startsRun)
        if startsRun {
            sourcePixels += area
            runs.append(Run(source: page, additive: add, immutable: immutable, start: instances.count))
        }
        let axes = SIMD4(Float(ax), Float(ay), Float(bx), Float(by))
        let params = endDelta.map { SIMD2<Float>($0) } ?? edges
        let pos = SIMD4(Float(matrix.tx), Float(matrix.ty), params.x, params.y)
        let maxOpacity = edges.y > 0 ? 32.0 : 1.0
        let color = SIMD4(Float(tint.x.clamped(to: 0...32)), Float(tint.y.clamped(to: 0...32)),
                          Float(tint.z.clamped(to: 0...32)), Float(opacity.clamped(to: 0...maxOpacity)))
        instances.append(Instance(axes: axes, placement: pos, color: color, tile: tile, transition: transition))
        return true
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
    private let bursts = ParticleBursts()
    private let instanceBuffers = MeshPoseBuffers(limit: 4 * 1024 * 1024)

    /// CI can store a premultiplied 8-bit sRGB sprite without expanding
    /// the entire sheet to half floats. Keep extended, color-managed and
    /// straight-alpha inputs in half precision through interpolation.
    static func uploadFormat(_ image: CIImage) -> MTLPixelFormat {
        guard let base = image.cgImage, base.bitsPerComponent == 8, base.decode == nil,
              let space = base.colorSpace,
              space.name == CGColorSpace.sRGB || space == CGColorSpaceCreateDeviceRGB() else {
            return .rgba16Float
        }
        switch base.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast, .premultipliedFirst, .premultipliedLast: return .rgba8Unorm
        default: return .rgba16Float
        }
    }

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

    func batch(_ bounds: CGRect, over background: CIImage, normalMap: CIImage?, refraction: Double?,
               budget: ParticleFrameBudget) -> SpriteBatch {
        let result = SpriteBatch(bounds, budget: budget)
        result.bursts = bursts
        result.flush = { [self] page in
            try drawPage(page, over: background, normalMap: normalMap, refraction: refraction)
        }
        return result
    }

    func draw(_ batch: SpriteBatch, over background: CIImage, normalMap: CIImage?, refraction: Double?) throws -> CIImage {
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
        stream.registerCanvas(image, texture: output)
        return image
    }

    private func drawPage(_ batch: SpriteBatch, over background: CIImage, normalMap: CIImage?,
                          refraction: Double?) throws -> MTLTexture {
        if uploadGeneration != stream.generation {
            uploads.removeAll()
            cachedBytes = 0
            uploadGeneration = stream.generation
        }
        let bytes = batch.instances.count * MemoryLayout<SpriteBatch.Instance>.stride
        // Occupancy changes each frame. Round the upload to a page so a
        // changing count does not create a new slot for every length.
        let length = (bytes + 4095) & ~4095
        guard let commands = stream.commandBuffer(),
              let buffer = instanceBuffers.acquire(length: length, for: commands) else {
            throw SceneDrawingError.budget("sprite buffers")
        }
        batch.instances.withUnsafeBytes { data in
            if let base = data.baseAddress { buffer.contents().copyMemory(from: base, byteCount: bytes) }
        }
        var sampled = [ObjectIdentifier: MTLTexture]()
        var staged = [(CIImage, MTLTexture)]()
        var stagedBytes = 0
        // Reuse a sole-owner render target only when no sprite, normal
        // map or refraction pass needs to sample its earlier contents.
        var target = batch.intermediate
        if target == nil, refraction == nil, normalMap !== background,
           !batch.runs.contains(where: { $0.source === background }),
           background.extent == batch.bounds, let previous = stream.takeCanvas(background),
           previous.pixelFormat == .rgba16Float, previous.usage.contains([.renderTarget, .shaderRead]),
           CGFloat(previous.width) == batch.bounds.width, CGFloat(previous.height) == batch.bounds.height,
           previous.width * previous.height <= 33_554_432 {
            target = previous
        }
        // Retained attachments still count against the per-pass budget.
        var pixels = target.map { $0.width * $0.height } ?? 0
        var reused = pixels
        func upload(_ image: CIImage, copy: Bool = false, immutable: Bool = false) throws -> MTLTexture {
            let key = ObjectIdentifier(image)
            if !copy, let hit = sampled[key] { return hit }
            let rect = image.extent.integral
            guard (1...16384).contains(rect.width), (1...16384).contains(rect.height),
                  rect.width * rect.height <= 33_554_432 else { throw SceneDrawingError.budget("particle texture") }
            // Small, immutable particle artwork is often reduced to just
            // a few pixels. Account for every mip level on cache hits too.
            let mipmapped = immutable && rect.width >= 4 && rect.height >= 4
                && rect.width <= 2048 && rect.height <= 2048
            var footprint = Int(rect.width * rect.height)
            if mipmapped {
                var w = Int(rect.width), h = Int(rect.height)
                while w > 1 || h > 1 {
                    w = max(1, w / 2)
                    h = max(1, h / 2)
                    footprint += w * h
                }
            }
            pixels += footprint
            guard pixels <= 50_331_648 else { throw SceneDrawingError.budget("sprite surface memory") }
            if immutable, let (_, texture) = uploads[key] {
                reused += footprint
                sampled[key] = texture
                return texture
            }
            if !copy, let texture = stream.texture(for: image), texture.usage.contains(.shaderRead),
               CGFloat(texture.width) == rect.width, CGFloat(texture.height) == rect.height {
                reused += footprint
                sampled[key] = texture
                return texture
            }
            let format = immutable ? Self.uploadFormat(image) : .rgba16Float
            let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
                width: Int(rect.width), height: Int(rect.height), mipmapped: mipmapped)
            spec.usage = [.shaderRead, .shaderWrite, .renderTarget]
            spec.storageMode = .private
            guard let tex = immutable ? device.makeTexture(descriptor: spec) : stream.temporary(spec, reusing: &reused) else {
                throw SceneDrawingError.budget("sprite attachment")
            }
            context.render(image, to: tex, commandBuffer: commands, bounds: rect, colorSpace: space)
            if mipmapped {
                guard let blit = commands.makeBlitCommandEncoder() else {
                    throw SceneDrawingError.invalid("particle mipmaps")
                }
                blit.generateMipmaps(for: tex)
                blit.endEncoding()
            }
            if immutable, uploads.count + staged.count < 32,
               tex.allocatedSize <= 32 * 1024 * 1024 - cachedBytes - stagedBytes {
                staged.append((image, tex))
                stagedBytes += tex.allocatedSize
            }
            if !copy { sampled[key] = tex }
            return tex
        }
        let output = try target ?? upload(background, copy: true)
        let textures = try batch.runs.map { try upload($0.source, immutable: $0.immutable) }
        let backdrop = try refraction != nil ? upload(background) : textures[0]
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
            let refractive = run.source === batch.firstTexture && refraction != nil
            var params = SIMD4<Float>(normalMap == nil ? 0 : Float(refraction ?? 0), run.additive ? -1 : 0,
                                      refractive ? 1 : 0, batch.clampRefraction && !run.additive ? 1 : 0)
            encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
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
    struct Sprite { float4 axes, pos, color, tile, transition; };
    struct Vertex {
        float4 pos [[position]]; float2 uv; float4 color;
        float2 edges [[flat]]; float4 tile [[flat]]; float4 transition [[flat]]; float4 directions [[flat]];
    };
    vertex Vertex placeSprite(uint v [[vertex_id]], uint i [[instance_id]], device const Sprite *data [[buffer(0)]],
                              constant float2 &scale [[buffer(1)]]) {
        Sprite s = data[i];
        float2 local = float2(v & 1, v >> 1);
        float2 pixel = s.pos.xy + local.x * s.axes.xy + local.y * s.axes.zw;
        bool ribbon = s.tile.x < 0;
        if (ribbon) {
            pixel += local.x * local.y * s.pos.zw;
            // A negative upper edge marks a ribbon in the fragment pass.
            s.pos.zw = float2(0,-1);
            s.tile.x = 0;
        }
        float2 ndc = pixel * scale - 1;
        float2 right = s.axes.xy / max(length(s.axes.xy), 1e-6f);
        float2 up = s.axes.zw / max(length(s.axes.zw), 1e-6f);
        return {float4(ndc.x,-ndc.y,0,1),mix(s.tile.xy,s.tile.zw,local),s.color,s.pos.zw,
                ribbon ? float4(0,0,1,1) : s.tile, s.transition, float4(right,up)};
    }
    fragment float4 shadeSprite(Vertex v [[stage_in]], texture2d<float> color [[texture(0)]],
                                texture2d<float> scene [[texture(1)]], texture2d<float> normals [[texture(2)]],
                                constant float4 &params [[buffer(0)]]) {
        float strength = params.x;
        constexpr sampler s(address::clamp_to_edge, filter::linear);
        constexpr sampler filtered(address::clamp_to_edge, filter::linear, mip_filter::linear);
        // Thin ribbons and additive highlights lose their bright centers
        // when a mip averages both transparent edges into the same texel.
        // Keep one extra level of detail while retaining trilinear filtering.
        float lodBias = v.edges.y < 0 ? -1.0f : params.y;
        float4 tex;
        if (all(v.tile == float4(0,0,1,1))) {
            tex = color.sample(filtered, v.uv, bias(lodBias));
        } else {
            // Respect the original footprint before clamping edges. The
            // half-texel inset must cover the coarser trilinear sample too.
            float limit = min(v.transition.w, float(color.get_num_mip_levels() - 1));
            float lod = clamp(color.calculate_unclamped_lod(filtered, v.uv) + lodBias, 0.0f, limit);
            float2 inset = exp2(ceil(lod) - 1) / float2(color.get_width(),color.get_height());
            float2 uv = clamp(v.uv, v.tile.xy + inset, v.tile.zw - inset);
            tex = color.sample(filtered, uv, level(lod));
            if (v.transition.z > 0) {
                tex = mix(tex, color.sample(filtered, uv + v.transition.xy, level(lod)), v.transition.z);
            }
        }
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
        if (params.z != 0) {
            float2 uv = v.pos.xy / float2(scene.get_width(),scene.get_height());
            if (strength != 0) {
                // Particle normal maps store XY in AG and the displacement
                // mask in R. Undo Core Image premultiplication before decoding.
                float4 packed = normals.sample(s,v.uv);
                float2 maskY = packed.rg / max(packed.a, 1e-6f);
                float2 n = float2(packed.a,maskY.y) * 2 - 1;
                // The map points down in texture space, up on the canvas.
                float2 offset = v.directions.xy * n.x - v.directions.zw * n.y;
                uv += offset * (strength * maskY.x * v.color.a);
            }
            // The sprite modulates the refracted scene even without a normal map.
            tex.rgb *= scene.sample(s,uv).rgb;
        }
        float3 rgb = tex.rgb * v.color.rgb;
        // Clamp the unpremultiplied SDR result after refraction and tint,
        // before applying particle opacity and source-over blending.
        if (params.z != 0 && params.w != 0) rgb = min(rgb, tex.aaa);
        return float4(rgb, tex.a) * v.color.a;
    }
    """
}
