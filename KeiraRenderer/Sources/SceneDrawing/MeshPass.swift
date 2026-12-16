// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import simd

struct MeshLight {
    var positionAndKind: SIMD4<Float>
    var colorAndRange: SIMD4<Float>
    var directionAndCone: SIMD4<Float>
    var effects: SIMD4<Float>
}

struct SceneLight {
    private let kind: Float
    private let intensity: Track
    private let radius: Track
    private let cone: Track
    private let shadow: Track
    private let volume: Track
    private let endpoint: Track

    init(_ object: Object, bindings: Bindings) throws {
        let source = object["light"] as? Object ?? object
        let name = object["light"] as? String ?? source["type"] as? String ?? "point"
        switch name.lowercased() {
        case "directional", "ldirectional", "sun": kind = 0
        case "point", "lpoint": kind = 1
        case "spot", "spotlight", "lspot": kind = 2
        case "tube", "ltube": kind = 3
        default: throw SceneDrawingError.unsupported("light type \(name)")
        }
        intensity = try bindings.track(source, "intensity", .white)
        endpoint = try bindings.track(source, "controlpoint", .zero, count: 3)
        radius = try bindings.track(source, source["radius"] != nil ? "radius" : "range", Vector(repeating: 500))
        cone = try bindings.track(source, "angle", Vector(repeating: 45))
        let casts = try bindings.scalar(source, "castshadows", 0) != 0
        shadow = try bindings.track(source, "shadowstrength", Vector(repeating: casts ? 0.5 : 0))
        let haze = try bindings.scalar(source, "volumetric", 0) != 0
        volume = try bindings.track(source, "volumetricstrength", Vector(repeating: haze ? 0.5 : 0))
    }

    var isStatic: Bool {
        intensity.isConstant && radius.isConstant && cone.isConstant && shadow.isConstant &&
            volume.isConstant && endpoint.isConstant
    }

    func sample(time: Double, position: SIMD3<Float>, angles: Vector, color: Vector, scale: Double,
                quality: SceneQuality) -> MeshLight {
        let rotation = meshRotation(angles)
        let control = endpoint.at(time) * scale
        let axis = kind == 3 ? SIMD4<Float>(Float(control.x), Float(control.y), Float(control.z), 0)
                             : SIMD4<Float>(0, 0, 1, 0)
        let direction = rotation * axis
        let energy = intensity.at(time).x.clamped(to: 0...1_024)
        let rgb = SIMD3<Float>(Float(color.x), Float(color.y), Float(color.z)) * Float(energy)
        let angle = cone.at(time).x.clamped(to: 0.1...179)
        let opacity = quality.shadows ? shadow.at(time).x.clamped(to: 0...1) : 0
        let density = quality.volumetrics ? volume.at(time).x.clamped(to: 0...8) : 0
        return MeshLight(positionAndKind: SIMD4(position, kind),
                         colorAndRange: SIMD4(rgb, Float(max(0.001, radius.at(time).x * scale))),
                         directionAndCone: SIMD4(direction.x, direction.y, direction.z, Float(cos(angle * .pi / 360))),
                         effects: SIMD4(Float(opacity), Float(density), 0, 0))
    }
}

func meshRotation(_ degrees: Vector) -> simd_float4x4 {
    let x = simd_quatf(angle: Float(degrees.x * .pi / 180), axis: SIMD3(1, 0, 0))
    let y = simd_quatf(angle: Float(degrees.y * .pi / 180), axis: SIMD3(0, 1, 0))
    let z = simd_quatf(angle: Float(degrees.z * .pi / 180), axis: SIMD3(0, 0, 1))
    return simd_float4x4(z * y * x)
}

struct MeshDraw {
    let index: Int
    let transform: simd_float4x4
    let perspective: Bool
    let color: CIImage
    let normals: CIImage?
    let emissive: CIImage?
    let lighting: Bool
    let roughness: Double
    let metalness: Double
    let emission: Double
    let reflection: Double
    let castsShadow: Bool
    var posedVertices: [MeshVertex]? = nil
    var mask: CIImage? = nil
    var specularTint: Vector = .white
    var emissiveColor: Vector = .white
    var vertexRange: Range<Int>? = nil
    var lightMap: CIImage? = nil
    var detailInAlpha = false
    var secondUV = false
    var additive = false
}

/// A run of consecutive model layers shares a depth buffer. Image, text and
/// particle layers retain their authored stacking order around these runs.
final class MeshPass {
    static let batchLimit = 8
    private static let uploadLimit = 33_554_432

    /// Only generated image planes map the entire texture exactly once.
    /// Preserve at least one texel per projected pixel along both axes,
    /// leaving fractional level selection to the GPU. Arbitrary UVs,
    /// skinned meshes and perspective foreshortening keep their full data.
    static func uploadSize(_ source: CGSize, projected: CGSize?) -> CGSize {
        guard let projected, projected.width > 0, projected.height > 0 else { return source }
        var result = source
        while floor(result.width / 2) >= projected.width, floor(result.height / 2) >= projected.height {
            result = CGSize(width: floor(result.width / 2), height: floor(result.height / 2))
        }
        return result
    }

    private struct UploadKey: Hashable {
        let source: ObjectIdentifier
        let width: Int
        let height: Int
        let normal: Bool
        let mipmapped: Bool
    }
    private struct Uniforms {
        let model: simd_float4x4
        let camera: simd_float4x4
        let eye: SIMD4<Float>
        let viewport: SIMD4<Float>
        let ambient: SIMD4<Float>
        let surface: SIMD4<Float>
        let specular: SIMD4<Float>
        let emission: SIMD4<Float>
        let maps: SIMD4<Float>
        var flags: SIMD4<Float>
        var shadow: SIMD4<Float> = .zero
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let additivePipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let geometry: [Int: MTLBuffer]
    private let imagePlanes: [CGSize?]
    private var poses: [Int: MTLBuffer] = [:]
    private let context: CIContext
    private let linear: CGColorSpace

    init(meshes: [SceneMesh?]) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw SceneDrawingError.unsupported("3D rendering without Metal")
        }
        self.device = device
        self.queue = queue
        linear = space
        context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "projectMesh")
        descriptor.fragmentFunction = library.makeFunction(name: "shadeSurface")
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .rgba16Float
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        // Surface RGB is already multiplied by its opacity. Preserve the
        // destination color when adding a glow, while retaining coverage.
        attachment.destinationRGBBlendFactor = .one
        additivePipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .lessEqual
        test.isDepthWriteEnabled = true
        guard let state = device.makeDepthStencilState(descriptor: test) else {
            throw SceneDrawingError.invalid("depth state")
        }
        depth = state
        var geometry: [Int: MTLBuffer] = [:]
        for (index, mesh) in meshes.enumerated() {
            guard let mesh else { continue }
            let buffer = mesh.vertices.withUnsafeBytes { bytes -> MTLBuffer? in
                guard let base = bytes.baseAddress else { return nil }
                return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
            }
            guard let buffer else { throw SceneDrawingError.budget("mesh vertex buffers") }
            geometry[index] = buffer
        }
        self.geometry = geometry
        imagePlanes = meshes.map { $0?.imagePlaneSize }
    }

    func render(_ draws: [MeshDraw], size: CGSize, lights: [MeshLight], background: CIImage,
                ambient: Vector, focalLength: Double, sampling: SceneLayerSampling = SceneLayerSampling(),
                camera: SceneWorldCamera.View? = nil) throws -> CIImage {
        guard size.width.rounded() == size.width, size.height.rounded() == size.height,
              let buffer = queue.makeCommandBuffer() else { throw SceneDrawingError.invalid("3D viewport") }
        // A render completes its command buffer before returning. Reuse one
        // upload per animated layer for all shadow and surface draws this frame.
        var uploaded = Set<Int>()
        for draw in draws {
            guard let pose = draw.posedVertices else { continue }
            guard let bind = geometry[draw.index], pose.count == bind.length / MemoryLayout<MeshVertex>.stride,
                  uploaded.insert(draw.index).inserted else {
                throw SceneDrawingError.invalid("posed mesh")
            }
            guard let target = poses[draw.index] ?? device.makeBuffer(length: bind.length, options: .storageModeShared) else {
                throw SceneDrawingError.budget("posed mesh buffers")
            }
            pose.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { target.contents().copyMemory(from: base, byteCount: bytes.count) }
            }
            poses[draw.index] = target
        }
        func texture(_ size: CGSize, _ format: MTLPixelFormat, _ usage: MTLTextureUsage,
                     mipmapped: Bool = false) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(size.width),
                                                                     height: Int(size.height), mipmapped: mipmapped)
            descriptor.storageMode = .private
            descriptor.usage = usage
            if mipmapped {
                if let texture = device.makeTexture(descriptor: descriptor) { return texture }
                descriptor.mipmapLevelCount = 1
            }
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw SceneDrawingError.budget("Metal textures")
            }
            return texture
        }
        let seeded = draws.contains(where: \.additive)
        let output = try texture(size, .rgba16Float, seeded ? [.renderTarget, .shaderRead, .shaderWrite]
                                                           : [.renderTarget, .shaderRead])
        if seeded {
            context.render(background, to: output, commandBuffer: buffer, bounds: CGRect(origin: .zero, size: size),
                           colorSpace: linear)
        }
        let z = try texture(size, .depth32Float, .renderTarget)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = seeded ? .load : .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.depthAttachment.texture = z
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        // Keep the original path for batches that already fit. Even when
        // minifying, bound source work as well as actual GPU allocations.
        let needsReflection = draws.contains(where: { $0.reflection > 0 })
        var sourcePixels = needsReflection ? 1_024 * 1_024 : 0
        for draw in draws {
            for image in [draw.color, draw.normals, draw.emissive, draw.mask, draw.lightMap].compactMap({ $0 }) {
                let size = image.extent.integral.size
                guard (1...16_384).contains(size.width), (1...16_384).contains(size.height),
                      size.width * size.height <= CGFloat(Self.uploadLimit) else {
                    throw SceneDrawingError.budget("model texture size")
                }
                sourcePixels += Int(size.width * size.height)
            }
        }
        guard sourcePixels <= 4 * Self.uploadLimit else { throw SceneDrawingError.budget("model texture filtering") }
        let compact = sourcePixels > Self.uploadLimit
        var pixels = 0
        var cached = [UploadKey: MTLTexture]()
        func upload(_ input: CIImage, projected: CGSize? = nil, normal: Bool = false,
                    albedo: Bool = false) throws -> MTLTexture {
            var bounds = input.extent.integral
            let size = Self.uploadSize(bounds.size, projected: compact ? projected : nil)
            let mipmapped = albedo && (projected.map { size.width > $0.width || size.height > $0.height } ?? true)
            let key = UploadKey(source: ObjectIdentifier(input), width: Int(size.width), height: Int(size.height),
                                normal: normal, mipmapped: mipmapped)
            if let existing = cached[key] { return existing }
            pixels += key.width * key.height
            guard pixels <= Self.uploadLimit else { throw SceneDrawingError.budget("model texture samples") }
            var image = input
            if size != bounds.size {
                let centered = input.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                let scale = CGAffineTransform(scaleX: size.width / bounds.width, y: size.height / bounds.height)
                bounds = CGRect(origin: .zero, size: size)
                image = sampling.place(centered, by: scale, croppedTo: bounds)
            }
            let result = try texture(size, .rgba16Float, [.shaderRead, .shaderWrite, .renderTarget],
                                     mipmapped: mipmapped && sampling.reservePyramid(for: size))
            context.render(image, to: result, commandBuffer: buffer, bounds: bounds,
                           colorSpace: normal ? (CGColorSpace(name: CGColorSpace.sRGB) ?? linear) : linear)
            if result.mipmapLevelCount > 1 {
                guard let blit = buffer.makeBlitCommandEncoder() else { throw SceneDrawingError.invalid("mesh mips") }
                blit.generateMipmaps(for: result)
                blit.endEncoding()
            }
            cached[key] = result
            return result
        }
        func projectedSize(_ draw: MeshDraw) -> CGSize? {
            guard camera == nil, imagePlanes.indices.contains(draw.index), let span = imagePlanes[draw.index],
                  draw.posedVertices == nil else { return nil }
            let (x, y, _, origin) = draw.transform.columns
            if draw.perspective && (x.z != 0 || y.z != 0) { return nil }
            let w = draw.perspective ? 1 - origin.z / Float(focalLength) : 1
            guard w > 0 else { return nil }
            return CGSize(width: span.width * CGFloat(hypot(x.x, x.y) / w),
                          height: span.height * CGFloat(hypot(y.x, y.y) / w))
        }
        let inputs = try draws.map { draw in
            let projected = projectedSize(draw)
            let base = try upload(draw.color, projected: projected, albedo: true)
            return try [base, draw.normals.map { try upload($0, projected: projected, normal: true) } ?? base,
                        draw.emissive.map { try upload($0, projected: projected) } ?? base,
                        draw.mask.map { try upload($0, projected: projected, normal: true) } ?? base,
                        draw.lightMap.map { try upload($0) } ?? base]
        }
        let reflection: MTLTexture?
        if needsReflection {
            let downscale = min(1, 1024 / max(size.width, size.height))
            reflection = try upload(background.transformed(by: CGAffineTransform(scaleX: downscale, y: downscale)))
        } else {
            reflection = nil
        }
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw SceneDrawingError.invalid("mesh pass")
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        var lightBuffer = lights
        if lights.isEmpty {
            lightBuffer.append(MeshLight(positionAndKind: .zero, colorAndRange: .zero,
                                         directionAndCone: .zero, effects: .zero))
        }
        lightBuffer.withUnsafeBytes { bytes in
            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 1)
        }
        func encode(_ draw: MeshDraw, textures: [MTLTexture], shadow: MeshLight?) throws {
            guard let vertices = draw.posedVertices == nil ? geometry[draw.index] : poses[draw.index] else {
                encoder.endEncoding()
                throw SceneDrawingError.invalid("missing mesh")
            }
            let count = vertices.length / MemoryLayout<MeshVertex>.stride
            let range = draw.vertexRange ?? 0..<count
            guard range.lowerBound >= 0, range.upperBound <= count, !range.isEmpty,
                  range.lowerBound.isMultiple(of: 3), range.count.isMultiple(of: 3) else {
                encoder.endEncoding()
                throw SceneDrawingError.invalid("model surface range")
            }
            func tint(_ color: Vector, mask: Bool = false) -> SIMD4<Float> {
                SIMD4(Float(color.x.clamped(to: 0...64)), Float(color.y.clamped(to: 0...64)),
                      Float(color.z.clamped(to: 0...64)), mask ? 1 : 0)
            }
            var uniforms = Uniforms(
                model: draw.transform,
                camera: camera?.clip ?? matrix_identity_float4x4,
                eye: camera.map { SIMD4($0.eye, 1) } ?? SIMD4(Float(size.width / 2), Float(size.height / 2), Float(focalLength), 0),
                viewport: SIMD4(Float(size.width), Float(size.height), Float(focalLength), camera != nil || draw.perspective ? 1 : 0),
                ambient: SIMD4(Float(ambient.x), Float(ambient.y), Float(ambient.z), Float(lights.count)),
                surface: SIMD4(Float(draw.roughness), Float(draw.metalness), Float(draw.emission), draw.lighting ? 1 : 0),
                specular: tint(draw.specularTint, mask: draw.mask != nil), emission: tint(draw.emissiveColor),
                maps: SIMD4(draw.lightMap == nil ? 0 : 1, draw.detailInAlpha ? 1 : 0, draw.secondUV ? 1 : 0, 0),
                flags: SIMD4(draw.normals == nil ? 0 : 1, draw.emissive == nil ? 0 : 1, 0, Float(draw.reflection))
            )
            if let shadow {
                uniforms.flags.z = shadow.effects.x
                uniforms.shadow = shadow.positionAndKind
                if shadow.positionAndKind.w == 0 {
                    uniforms.shadow = shadow.directionAndCone
                    uniforms.shadow.w = 0
                }
            }
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
            encoder.setFragmentTexture(reflection ?? textures[0], index: 5)
            encoder.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
        }
        let shadowLights = lights.filter { $0.effects.x > 0 }
        guard shadowLights.count <= 4 else {
            encoder.endEncoding()
            throw SceneDrawingError.budget("shadow lights")
        }
        // Project casters onto the wallpaper plane behind the 3D batch.
        encoder.setDepthStencilState(nil)
        for light in shadowLights {
            for (draw, textures) in zip(draws, inputs) where draw.castsShadow {
                try encode(draw, textures: textures, shadow: light)
            }
        }
        encoder.setDepthStencilState(depth)
        for (draw, textures) in zip(draws, inputs) {
            encoder.setRenderPipelineState(draw.additive ? additivePipeline : pipeline)
            try encode(draw, textures: textures, shadow: nil)
        }
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        guard buffer.status == .completed, let image = CIImage(mtlTexture: output, options: [.colorSpace: linear]) else {
            throw SceneDrawingError.invalid("Metal mesh output")
        }
        return image
    }

    // Only this fixed application source is compiled. No project-supplied code,
    // preprocessor options or shader names are interpolated into the library.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 point, normal, uv; };
    struct Params { float4x4 model, camera; float4 eye, viewport, ambient, surface, specular, emission, maps, flags, shadow; };
    struct Light { float4 positionKind, colorRange, directionCone, effects; };
    struct Raster {
        float4 clip [[position]];
        float3 world;
        float3 normal;
        float2 uv;
        float2 lightUV;
        float coverage;
    };
    vertex Raster projectMesh(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                              constant Params &p [[buffer(1)]]) {
        Vertex v = vertices[id];
        float3 world = (p.model * v.point).xyz;
        if (p.flags.z > 0) {
            float3 light = p.shadow.w > 0 ? p.shadow.xyz - world : p.shadow.xyz;
            if (light.z <= 0.0001 || world.z <= 0) return {float4(0,0,-1,1), world, v.normal.xyz, v.uv.xy, v.uv.zw, 0};
            world.xy -= light.xy * world.z / light.z;
            world.z = 0;
        }
        float2 normalized = world.xy * 2.0 / p.viewport.xy - 1.0;
        float3 a = p.model[0].xyz, b = p.model[1].xyz, c = p.model[2].xyz;
        float3x3 normalMatrix(cross(b,c), cross(c,a), cross(a,b));
        float3 n = normalize(normalMatrix * v.normal.xyz) * sign(dot(a, cross(b,c)));
        float w = p.viewport.w > 0 ? 1.0 - world.z / p.viewport.z : 1.0;
        float depth = p.viewport.w > 0 ? w - 0.1 / p.viewport.z : 0.5 - world.z / 200000.0;
        float4 clip = p.eye.w > 0 ? p.camera * float4(world, 1) : float4(normalized.x, -normalized.y, depth, w);
        return {clip, world, n, v.uv.xy, v.uv.zw, 1 - v.normal.w};
    }

    fragment float4 shadeSurface(Raster f [[stage_in]], constant Params &p [[buffer(0)]],
                                 constant Light *lights [[buffer(1)]], texture2d<float> albedo [[texture(0)]],
                                 texture2d<float> normals [[texture(1)]], texture2d<float> emission [[texture(2)]],
                                 texture2d<float> mask [[texture(3)]], texture2d<float> lightMap [[texture(4)]],
                                 texture2d<float> background [[texture(5)]]) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler albedoSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
        float4 texel = albedo.sample(albedoSampler, f.uv);
        float3 dx = dfdx(f.world), dy = dfdy(f.world);
        float2 du = dfdx(f.uv), dv = dfdy(f.uv);
        float opacity = (p.maps.y > 0 ? 1.0f : texel.a) * f.coverage;
        float detail = p.maps.y > 0 ? texel.a : 1.0f;
        if (opacity < 0.0001) discard_fragment();
        if (p.flags.z > 0) return float4(0, 0, 0, opacity * p.flags.z);
        float3 base = texel.rgb / max(texel.a, 0.0001);
        // The generic image material packs its reflection and emission
        // controls into a single map. CI renders premultiplied RGBA.
        float4 controls = p.specular.w > 0 ? mask.sample(linearSampler, f.uv) : float4(1);
        float reflectedWeight = saturate(controls.b / max(controls.a, 0.0001f));
        float3 n = normalize(f.normal);
        if (p.flags.x > 0) {
            float3 tangent = dx * dv.y - dy * du.y;
            float det = du.x * dv.y - du.y * dv.x;
            if (abs(det) > 1e-12 && length(tangent) > 1e-12) {
                tangent = normalize(tangent) * sign(det);
                float3 bitangent = normalize(cross(n, tangent));
                float3 local = normals.sample(linearSampler, f.uv).xyz * 2.0 - 1.0;
                n = normalize(float3x3(tangent, bitangent, n) * local);
            }
        }
        float3 view = normalize(p.eye.xyz - f.world);
        float roughness = clamp(p.surface.x, 0.04, 1.0);
        float metalness = saturate(p.surface.y);
        float3 indirect = p.maps.x > 0 ? lightMap.sample(linearSampler, p.maps.z > 0 ? f.lightUV : f.uv).rgb
                                       : p.ambient.xyz;
        float3 result = p.surface.w > 0 ? base * indirect : base;
        for (int i = 0; i < int(p.ambient.w) && p.surface.w > 0; ++i) {
            Light light = lights[i];
            float3 direction = light.directionCone.xyz;
            float weight = 1;
            if (light.positionKind.w > 0) {
                float3 delta = light.positionKind.xyz - f.world;
                if (light.positionKind.w == 3) {
                    // A tube emits along its whole local control segment.
                    float3 segment = light.directionCone.xyz;
                    float along = saturate(-dot(delta, segment) / max(1e-6f, dot(segment, segment)));
                    delta += segment * along;
                }
                float dist = max(length(delta), 0.0001);
                direction = delta / dist;
                float range = saturate(1 - dist / light.colorRange.w);
                weight = range * range;
                if (light.positionKind.w == 2) {
                    float cutoff = light.directionCone.w;
                    weight *= smoothstep(cutoff, mix(cutoff, 1.0f, 0.25f), dot(direction, light.directionCone.xyz));
                }
                if (light.effects.y > 0) {
                    // Integrate the illuminated segment of the eye ray between
                    // the visible surface and the camera. Stop at the light range.
                    float3 ray = p.viewport.w > 0 ? view : float3(0,0,1);
                    float radius = light.colorRange.w;
                    float projection = dot(delta, ray);
                    float chord = sqrt(max(0.0f, radius * radius - dot(delta,delta) + projection * projection));
                    float start = max(0.0f, projection - chord);
                    float finish = min(projection + chord, length(p.eye.xyz - f.world));
                    float stride = max(0.0f, finish - start) / 8;
                    float scatter = 0;
                    for (int s = 0; s < 8; ++s) {
                        float3 sampleDir = delta - ray * (start + (s + 0.5) * stride);
                        float d = max(0.001f, length(sampleDir));
                        float attenuation = saturate(1 - d / radius);
                        float cone = light.positionKind.w == 2
                            ? smoothstep(light.directionCone.w, 1.0f, dot(sampleDir/d, light.directionCone.xyz)) : 1;
                        scatter += cone * attenuation * attenuation;
                    }
                    result += light.colorRange.rgb * (scatter * stride * light.effects.y / radius);
                }
            }
            float cosine = saturate(dot(direction, n));
            float3 h = (view + direction) / max(length(view + direction), 0.0001f);
            float spec = pow(saturate(dot(n, h)), max(2.0f, 2.0f / (roughness * roughness) - 2.0f));
            float3 reflectance = mix(float3(0.04), base, metalness);
            float3 fresnel = reflectance + (1 - reflectance) * pow(1.0f - saturate(dot(view, h)), 5.0f);
            result += (base * (1 - metalness) + fresnel * spec * p.specular.rgb * detail)
                      * light.colorRange.xyz * (cosine * weight);
        }
        if (p.flags.w > 0) {
            float3 reflected = reflect(-view, n);
            float2 coord = f.world.xy / p.viewport.xy + reflected.xy * 0.25;
            if (p.eye.w > 0) {
                float2 direction = (p.camera * float4(reflected, 0)).xy;
                coord = f.clip.xy / p.viewport.xy + clamp(direction, -1.0f, 1.0f) * 0.25;
            }
            float2 blur = float2(roughness * 0.06, 0);
            float3 sampleColor = background.sample(linearSampler, coord).rgb * 0.5;
            sampleColor += (background.sample(linearSampler, coord + blur).rgb
                         + background.sample(linearSampler, coord - blur).rgb
                         + background.sample(linearSampler, coord + blur.yx).rgb
                         + background.sample(linearSampler, coord - blur.yx).rgb) * 0.125;
            float amount = p.flags.w * reflectedWeight * detail;
            result = mix(result, sampleColor * p.specular.rgb * max(1.0f, amount),
                         saturate(amount * (1 - 0.5 * roughness)));
        }
        float3 glow = p.flags.y > 0 ? emission.sample(linearSampler, f.uv).rgb : base;
        result += glow * p.emission.rgb * p.surface.z * controls.a;
        return float4(min(max(result, 0.0f), 256.0f) * opacity, opacity);
    }
    """
}
