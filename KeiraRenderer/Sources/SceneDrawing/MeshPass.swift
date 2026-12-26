// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import simd

struct MeshLight {
    var positionAndKind: SIMD4<Float>
    var colorAndRange: SIMD4<Float>
    var directionAndCone: SIMD4<Float>
    var effects: SIMD4<Float>
    // Volume exponent, screen-to-scene XY factors and tube anchor fraction.
    var falloffAndScale: SIMD4<Float> = SIMD4(2, 1, 1, 0)
}

struct SceneLight {
    private let kind: Float
    private let intensity: Track
    private let radius: Track
    private let exponent: Track
    private let cone: Track
    private let innerCone: Track?
    private let planarAxis: Bool
    private let castsShadow, shadow: Track
    private let castsVolume, density, scattering, volumeExponent: Track
    private let endpoint: Track
    private let centeredTube: Bool

    var scriptType: String { ["ldirectional", "lpoint", "lspot", "ltube"][Int(kind)] }
    var scriptTracks: [String: Track] {
        var tracks = ["intensity": intensity, "radius": radius, "exponent": exponent,
                      "controlpoint": endpoint, "castshadow": castsShadow,
                      "castvolumetrics": castsVolume, "density": density,
                      "volumetricsscattering": scattering, "volumetricsexponent": volumeExponent]
        if let innerCone {
            tracks["outercone"] = cone
            tracks["innercone"] = innerCone
        }
        return tracks
    }

    var canScatter: Bool {
        (kind == 1 || kind == 2) && (!castsVolume.isConstant || castsVolume.at(0).x != 0)
    }

    init(_ object: Object, bindings: Bindings, planar: Bool = false) throws {
        let source = object["light"] as? Object ?? object
        let name = object["light"] as? String ?? source["type"] as? String ?? "point"
        switch name.lowercased() {
        case "directional", "ldirectional", "sun": kind = 0
        case "point", "lpoint": kind = 1
        case "spot", "spotlight", "lspot": kind = 2
        case "tube", "ltube": kind = 3
        default: throw SceneDrawingError.unsupported("light type \(name)")
        }
        func track(_ key: String, _ fallback: Double, alias: String? = nil) throws -> Track {
            let field = source[key] == nil ? alias ?? key : key
            return try bindings.layerTrack(source, field, Vector(repeating: fallback), property: key)
        }
        intensity = try track("intensity", 1)
        centeredTube = kind == 3 && source["controlpoint"] == nil && source["size"] != nil
        let span = try centeredTube ? bindings.vector(source, "size", .zero, count: 2).x : 0
        endpoint = try bindings.layerTrack(source, "controlpoint", Vector(span, 0, 0, 0), count: 3)
        radius = try track("radius", 500, alias: "range")
        exponent = try track("exponent", 2)
        planarAxis = planar && ["lspot", "ldirectional"].contains(name.lowercased())
        if kind == 2, source["outercone"] != nil || source["innercone"] != nil || source["angle"] == nil {
            cone = try track("outercone", 22.5)
            innerCone = try track("innercone", 0)
        } else {
            cone = try bindings.track(source, "angle", Vector(repeating: 45))
            innerCone = nil
        }
        // Exported scenes can keep density and falloff even when the
        // volume is switched off. Only the legacy strength implies enable.
        castsShadow = try track("castshadow", source["shadowstrength"] == nil ? 0 : 1, alias: "castshadows")
        shadow = try bindings.track(source, "shadowstrength", Vector(repeating: 0.5))
        castsVolume = try track("castvolumetrics", source["volumetricstrength"] == nil ? 0 : 1, alias: "volumetric")
        density = try track("density", 0.5, alias: "volumetricstrength")
        scattering = try track("volumetricsscattering", 1)
        volumeExponent = try track("volumetricsexponent", 2)
    }

    var isStatic: Bool {
        scriptTracks.values.allSatisfy(\.isConstant) && cone.isConstant && shadow.isConstant
    }

    func sample(time: Double, position: SIMD3<Float>, angles: Vector, color: Vector, scale: Double,
                quality: SceneQuality) -> MeshLight {
        let rotation = meshRotation(angles)
        let control = endpoint.at(time) * scale
        // In a flat export the light points along local +X. The shader
        // compares the direction from surface to light, hence the sign.
        let axis: SIMD4<Float>
        if kind == 3 { axis = SIMD4(Float(control.x), Float(control.y), Float(control.z), 0) }
        else { axis = planarAxis ? SIMD4(-1, 0, 0, 0) : SIMD4(0, 0, 1, 0) }
        let direction = rotation * axis
        let energy = intensity.at(time).x.clamped(to: 0...1_024)
        let rgb = SIMD3<Float>(Float(color.x), Float(color.y), Float(color.z)) * Float(energy)
        // Exported cone limits are measured from the axis. The single
        // angle form instead describes the full opening.
        let first = cone.at(time).x * (innerCone == nil ? 0.5 : 1)
        let second = innerCone?.at(time).x ?? 0
        let halfAngle = max(first, second).clamped(to: 0.05...89.95)
        let cutoff = Float(cos(halfAngle * .pi / 180))
        let inside = innerCone == nil ? cutoff + (1 - cutoff) * 0.25
            : Float(cos(min(first, second).clamped(to: 0.05...89.95) * .pi / 180))
        let opacity = quality.shadows && castsShadow.at(time).x != 0 ? shadow.at(time).x.clamped(to: 0...1) : 0
        let volume = quality.volumetrics && castsVolume.at(time).x != 0
            ? density.at(time).x.clamped(to: 0...8) * scattering.at(time).x.clamped(to: 0...8) : 0
        let vector = SIMD3(direction.x, direction.y, direction.z)
        return MeshLight(positionAndKind: SIMD4(position, kind),
                         colorAndRange: SIMD4(rgb, Float(max(0.001, radius.at(time).x * scale))),
                         directionAndCone: SIMD4(vector, cutoff),
                         effects: SIMD4(Float(opacity), Float(volume), Float(exponent.at(time).x.clamped(to: 0...32)), inside),
                         falloffAndScale: SIMD4(Float(volumeExponent.at(time).x.clamped(to: 0...32)), 1, 1,
                                                centeredTube ? 0.5 : 0))
    }
}

func meshRotation(_ degrees: Vector) -> simd_float4x4 {
    let x = simd_quatf(angle: Float(degrees.x * .pi / 180), axis: SIMD3(1, 0, 0))
    let y = simd_quatf(angle: Float(degrees.y * .pi / 180), axis: SIMD3(0, 1, 0))
    let z = simd_quatf(angle: Float(degrees.z * .pi / 180), axis: SIMD3(0, 0, 1))
    return simd_float4x4(z * y * x)
}

/// A warped 2D image may have noncoplanar vertices even if the layer is
/// positioned at Z = 0. Honor the image material's depth state so these
/// vertices don't cut holes in subsequently painted layers.
struct ImageMeshState {
    let testsDepth: Bool
    let writesDepth: Bool

    init(_ pass: Object) {
        testsDepth = ((pass["depthtest"] ?? pass["depthtesting"]) as? String)?.lowercased() != "disabled"
        writesDepth = ((pass["depthwrite"] ?? pass["depthwriting"]) as? String)?.lowercased() != "disabled"
    }
}

struct MeshDraw {
    enum ImageLighting: Float {
        case off = 0
        case finite = 1
        case parallel = 2
        case fourLights = 3
        case inverseSquare = 4
    }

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
    var cameraShift: CGPoint = .zero
    var imageLighting: ImageLighting = .off
    var imageState: ImageMeshState?
    var tileColor = false
    var tileNormals = false
    /// The effect has already filtered its color to the projected mesh grid.
    var fittedColor = false
    var surfaceTexture: MTLTexture? = nil
    struct Scroll {
        let phase: SIMD2<Float>
        var projection: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)?
    }
    var displayOpacity: Float?
    var scroll: Scroll?
    var scrollUV: SIMD4<Float>?
    var linearPlane: PlacedArtwork.LinearPlane?
    var normalFormat: Int? = nil

    /// 0 is absent, 1 is an RGB normal. Two-channel TEX data is decoded
    /// to alpha/green (2) or gray/alpha (3) by SceneInput.
    var normalEncoding: Float {
        guard normals != nil else { return 0 }
        switch normalFormat {
        case 4, 6, 7: return 2
        case 8: return 3
        default: return 1
        }
    }

    var program: MeshProgram?
    var reflected = false
    var modulation = SIMD4<Float>(repeating: 1)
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
        let channels: Bool
        let alphaOnly: Bool
        let linearPlane: Bool
    }
    private struct Uniforms {
        let model: simd_float4x4
        var camera: simd_float4x4
        var eye: SIMD4<Float>
        var viewport: SIMD4<Float>
        let ambient: SIMD4<Float>
        let surface: SIMD4<Float>
        var specular: SIMD4<Float>
        let emission: SIMD4<Float>
        let maps: SIMD4<Float>
        let projection: SIMD4<Float>
        var flags: SIMD4<Float>
        var shadow: SIMD4<Float> = .zero
        var shadowClip = matrix_identity_float4x4
        var shadowInfo: SIMD4<Float> = .zero
        var playback: SIMD4<Float> = .zero
        var modulation: SIMD4<Float> = .zero
        var sky: SIMD4<Float> = .zero
        var lightPosition: SIMD4<Float> = .zero
        var lightColor: SIMD4<Float> = .zero
        var spectrum = simd_float4x4(diagonal: .zero)
        var controls = (simd_float4x4(diagonal: .zero), simd_float4x4(diagonal: .zero), simd_float4x4(diagonal: .zero))
    }

    private let device: MTLDevice
    private let stream: SceneCommands
    private lazy var imageTransfer = MeshColorTransfer(device: device)
    private var uploadGeneration = 0
    private(set) var colorAttachment: MTLTexture?
    func releaseAttachment() { colorAttachment = nil }
    private let pipeline: MTLRenderPipelineState
    private let tileLighting: TileLighting?
    private let additivePipeline: MTLRenderPipelineState
    private let shadowLibrary: MTLLibrary
    private var shadowPipeline: MTLRenderPipelineState?
    private let shadowBounds: [MeshShadowMap.Bounds?]
    private let coverage: MeshCoverage?
    private let depth: MTLDepthStencilState
    private let readOnlyDepth: MTLDepthStencilState
    private let writeOnlyDepth: MTLDepthStencilState
    private let disabledDepth: MTLDepthStencilState
    private struct Geometry {
        // Animated indexed draws keep only their immutable triangle indices
        // here. The skinned vertex data lives in a leased upload buffer.
        let storage: MTLBuffer
        let vertexCount: Int
        let indexCount: Int?
    }
    private let geometry: [Int: Geometry]
    private let poseBuffers = MeshPoseBuffers()
    private let imagePlanes: [CGSize?]
    // Only immutable packed maps and decoded stills are retained. Keep the source alive so
    // ObjectIdentifier cannot be reused for a different image.
    private var maps = [UploadKey: (source: CIImage, texture: MTLTexture)]()
    private var mapPixels = 0
    private let context: CIContext
    private let linear: CGColorSpace

    /// A puppet often occupies only a corner of the screen. Keep the original
    /// viewport and move it by whole pixels into a smaller transparent target.
    static func puppetBounds(_ draws: [MeshDraw], size: CGSize) -> CGRect {
        let canvas = CGRect(origin: .zero, size: size)
        var lower = SIMD2<Float>(repeating: .infinity)
        var upper = -lower
        var remaining = 32_768
        for draw in draws {
            guard let pose = draw.posedVertices, pose.count <= remaining,
                  !draw.perspective, !draw.additive, draw.program == nil else { return canvas }
            remaining -= pose.count
            for vertex in pose {
                let world = draw.transform * vertex.position
                let point = SIMD2(world.x, world.y)
                lower = simd_min(lower, point)
                upper = simd_max(upper, point)
            }
        }
        guard all(lower .< upper), all(abs(lower) .< 16_777_216), all(abs(upper) .< 16_777_216) else { return canvas }
        // Keep neighboring derivatives on the same 2x2 pixel grid.
        let origin = floor(lower / 2) * 2 - 2
        let span = ceil(upper / 2) * 2 + 2 - origin
        let region = canvas.intersection(CGRect(x: CGFloat(origin.x), y: CGFloat(origin.y),
                                                width: CGFloat(span.x), height: CGFloat(span.y)))
        guard !region.isEmpty, region.width * region.height < size.width * size.height * 0.75 else { return canvas }
        return region
    }

    // Keep the linear color attachment on the GPU tile until all depth
    // tests and translucent blends have run. Resolve once over the SDR
    // background without storing and rereading a screen-sized intermediate.
    private struct TileLighting {
        let surface, resolve: MTLRenderPipelineState
        init?(device: MTLDevice, library: MTLLibrary, descriptor: MTLRenderPipelineDescriptor) {
            guard device.supportsFamily(.apple4), let state = descriptor.copy() as? MTLRenderPipelineDescriptor,
                  let fragment = library.makeFunction(name: "resolveImageLighting") else { return nil }
            let constants = MTLFunctionConstantValues()
            var image = true
            constants.setConstantValue(&image, type: .bool, index: 0)
            guard let shade = try? library.makeFunction(name: "shadeSurface", constantValues: constants) else { return nil }
            state.fragmentFunction = shade
            let canvas = state.colorAttachments[1]!
            canvas.pixelFormat = .rgba16Float
            canvas.writeMask = []
            guard let surface = try? device.makeRenderPipelineState(descriptor: state) else { return nil }
            self.surface = surface
            state.vertexFunction = library.makeFunction(name: "meshSeedVertex")
            state.fragmentFunction = fragment
            state.colorAttachments[0].writeMask = []
            state.colorAttachments[0].isBlendingEnabled = false
            canvas.writeMask = .all
            canvas.isBlendingEnabled = true
            canvas.sourceRGBBlendFactor = .one
            canvas.sourceAlphaBlendFactor = .one
            canvas.destinationRGBBlendFactor = .oneMinusSourceAlpha
            canvas.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let resolve = try? device.makeRenderPipelineState(descriptor: state) else { return nil }
            self.resolve = resolve
        }

        static let shader = """
        \(MeshColorTransfer.conversion)
        struct LitColor { half4 value [[color(1)]]; };
        fragment LitColor resolveImageLighting(half4 value [[color(0)]]) {
            return LitColor{half4(displayColor(float4(value)))};
        }
        """
    }

    init(meshes: [SceneMesh?], programs: Bool = false, stream: SceneCommands? = nil,
         puppets: [ScenePuppet?] = [], samples: Int = 1) throws {
        let stream = try stream ?? SceneCommands()
        self.stream = stream
        let queue = stream.queue, device = queue.device
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw SceneDrawingError.unsupported("3D rendering without Metal")
        }
        self.device = device
        linear = space
        context = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates: false])
        let fixed = programs ? VehicleShaders.source + "\n" + MolecularShaders.source + "\n" + SynthShaders.source : ""
        let source = Self.shader.replacingOccurrences(of: "/* MATERIALS */", with: fixed) +
            (device.supportsFamily(.apple4) ? "\n" + TileLighting.shader : "")
        let library = try device.makeLibrary(source: (programs ? "#define MESH_PROGRAMS 1\n" : "") + source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        shadowLibrary = library
        shadowBounds = meshes.map { $0.map(MeshShadowMap.Bounds.init) }
        descriptor.vertexFunction = library.makeFunction(name: "projectMesh")
        descriptor.fragmentFunction = try library.makeFunction(name: "shadeSurface", constantValues: MTLFunctionConstantValues())
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .rgba16Float
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        tileLighting = TileLighting(device: device, library: library, descriptor: descriptor)
        // Surface RGB is already multiplied by its opacity. Preserve the
        // destination color when adding a glow, while retaining coverage.
        attachment.destinationRGBBlendFactor = .one
        additivePipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        coverage = MeshCoverage(device: device, library: library, descriptor: descriptor, requested: samples)
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .lessEqual
        test.isDepthWriteEnabled = true
        guard let state = device.makeDepthStencilState(descriptor: test) else {
            throw SceneDrawingError.invalid("depth state")
        }
        depth = state
        test.isDepthWriteEnabled = false
        guard let read = device.makeDepthStencilState(descriptor: test) else { throw SceneDrawingError.invalid("depth test") }
        readOnlyDepth = read
        test.isDepthWriteEnabled = true
        test.depthCompareFunction = .always
        guard let write = device.makeDepthStencilState(descriptor: test) else { throw SceneDrawingError.invalid("depth write") }
        writeOnlyDepth = write
        // Keep a valid state bound to the depth attachment even for overlays.
        // Some virtual GPUs reject a nil state. Always pass and leave depth intact.
        test.isDepthWriteEnabled = false
        guard let disabled = device.makeDepthStencilState(descriptor: test) else {
            throw SceneDrawingError.invalid("disabled depth state")
        }
        disabledDepth = disabled
        var geometry: [Int: Geometry] = [:]
        for (index, mesh) in meshes.enumerated() {
            guard let mesh else { continue }
            if puppets.indices.contains(index), let pose = puppets[index]?.indexedPose {
                guard pose.indices.count == mesh.vertices.count,
                      pose.indices.allSatisfy({ Int($0) < pose.vertexCount }) else {
                    throw SceneDrawingError.invalid("posed mesh topology")
                }
                guard let indices = device.makeBuffer(bytes: pose.indices,
                                                      length: pose.indices.count * MemoryLayout<UInt16>.stride,
                                                      options: .storageModeShared) else {
                    throw SceneDrawingError.budget("mesh index buffers")
                }
                geometry[index] = Geometry(storage: indices, vertexCount: pose.vertexCount, indexCount: pose.indices.count)
                continue
            }
            let buffer = mesh.vertices.withUnsafeBytes { bytes -> MTLBuffer? in
                guard let base = bytes.baseAddress else { return nil }
                return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
            }
            guard let buffer else { throw SceneDrawingError.budget("mesh vertex buffers") }
            geometry[index] = Geometry(storage: buffer, vertexCount: mesh.vertices.count, indexCount: nil)
        }
        self.geometry = geometry
        imagePlanes = meshes.map { $0?.imagePlaneSize }
    }

    func render(_ draws: [MeshDraw], size: CGSize, lights: [MeshLight], background: CIImage,
                ambient: Vector, focalLength: Double, sampling: SceneLayerSampling = SceneLayerSampling(),
                camera: SceneWorldCamera.View? = nil, time: Double = 0, spectrum: [Float] = [],
                sky: Vector = .zero, displayBlending: Bool = false, imageViewport: CGSize? = nil) throws -> CIImage {
        guard size.width.rounded() == size.width, size.height.rounded() == size.height,
              let buffer = stream.commandBuffer() else { throw SceneDrawingError.invalid("3D viewport") }
        if uploadGeneration != stream.generation {
            maps.removeAll()
            mapPixels = 0
            uploadGeneration = stream.generation
        }
        // The GPU may still be reading a previous frame's poses.
        var poses: [Int: MTLBuffer] = [:]
        for draw in draws {
            guard let pose = draw.posedVertices else { continue }
            guard let bind = geometry[draw.index], pose.count == bind.vertexCount,
                  poses[draw.index] == nil else {
                throw SceneDrawingError.invalid("posed mesh")
            }
            let length = pose.count * MemoryLayout<MeshVertex>.stride
            guard let target = poseBuffers.acquire(length: length, for: buffer) else {
                throw SceneDrawingError.budget("posed mesh buffers")
            }
            pose.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { target.contents().copyMemory(from: base, byteCount: bytes.count) }
            }
            poses[draw.index] = target
        }
        var reusedPixels = 0
        func texture(_ size: CGSize, _ format: MTLPixelFormat, _ usage: MTLTextureUsage,
                     mipmapped: Bool = false, transient: Bool = false) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(size.width),
                                                                     height: Int(size.height), mipmapped: mipmapped)
            descriptor.storageMode = .private
            descriptor.usage = usage
            if format == .depth32Float, camera == nil, device.supportsFamily(.apple1) {
                descriptor.storageMode = .memoryless
                if let depth = device.makeTexture(descriptor: descriptor) { return depth }
                descriptor.storageMode = .private
            }
            if mipmapped {
                if let texture = device.makeTexture(descriptor: descriptor) { return texture }
                descriptor.mipmapLevelCount = 1
            }
            guard let texture = transient ? stream.temporary(descriptor, reusing: &reusedPixels) : device.makeTexture(descriptor: descriptor) else {
                throw SceneDrawingError.budget("Metal textures")
            }
            return texture
        }
        // Packed SDR materials expect transparency, emission and subsequent
        // bloom in display space. Keep mixed batches and HDR in linear light.
        // An unlit 2D puppet is a textured image. Keep its deformation,
        // filtering and opacity in the same space as neighboring 2D images.
        let flat = displayBlending && camera == nil && draws.allSatisfy {
            !$0.lighting && !$0.perspective && $0.program == nil && $0.emission == 0 &&
            $0.reflection == 0 && !$0.detailInAlpha && $0.lightMap == nil
        }
        let encoded = displayBlending && (flat || draws.allSatisfy { $0.program != nil })
            ? CGColorSpace(name: CGColorSpace.extendedSRGB) : nil
        let outputColor = encoded ?? linear
        let seeded = draws.contains(where: \.additive)
        let needsReflection = draws.contains(where: { $0.reflection > 0 })
        let transfer = displayBlending && encoded == nil && !seeded &&
            (needsReflection || draws.allSatisfy { $0.imageLighting != .off }) &&
            camera == nil && stream.hasOrderedConsumer && draws.allSatisfy { !$0.perspective && $0.program == nil }
            ? imageTransfer : nil
        // A projected shadow can extend beyond every source vertex.
        let compactPose = camera == nil && !lights.contains { $0.effects.x > 0 }
        let full = CGRect(origin: .zero, size: size)
        let footprint = compactPose ? Self.puppetBounds(draws, size: size) : full
        // Large unlit puppet batches use ordinary premultiplied source-over
        // in display space. Draw into the previous exclusive canvas directly
        // and keep the independent, cleared depth buffer for this batch.
        var tile: TileLighting?
        var lighting: MTLTexture?
        if let tileLighting, transfer != nil, !needsReflection, coverage == nil, compactPose, footprint == full,
           lights.allSatisfy({ $0.effects.y == 0 }), draws.allSatisfy({
               $0.lighting && ($0.imageLighting == .parallel || $0.imageLighting == .finite) &&
                   $0.lightMap == nil && !$0.detailInAlpha && $0.metalness == 0
           }) {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(size.width),
                                                                height: Int(size.height), mipmapped: false)
            desc.usage = .renderTarget
            desc.storageMode = .memoryless
            lighting = device.makeTexture(descriptor: desc)
            if lighting != nil { tile = tileLighting }
        }
        let destination = (flat || tile != nil) && !seeded && compactPose && stream.hasOrderedConsumer &&
            footprint.width * footprint.height >= size.width * size.height * 0.25 &&
            background.extent == full ? stream.texture(for: background) : nil
        var backdrop: MTLTexture?
        if let destination, !draws.contains(where: { $0.surfaceTexture === destination }) {
            backdrop = stream.takeCanvas(background)
        }
        let region = backdrop != nil ? full : footprint
        let usage: MTLTextureUsage = seeded || transfer != nil ? [.renderTarget, .shaderRead, .shaderWrite]
                                                               : [.renderTarget, .shaderRead]
        let output = try backdrop ?? texture(region.size, .rgba16Float, usage, transient: true)
        if backdrop != nil { reusedPixels += output.width * output.height }
        // Keep 2D puppet batches, reflection maps and downstream effects
        // single-sampled. Resolve only the depth-tested geometry into output.
        let targets = flat ? nil : coverage?.targets(for: output, seeded: seeded)
        if seeded {
            context.render(background, to: targets?.background ?? output, commandBuffer: buffer,
                           bounds: CGRect(origin: .zero, size: size), colorSpace: outputColor)
        }
        let z = try targets?.depth ?? texture(region.size, .depth32Float, .renderTarget)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets?.color ?? output
        pass.colorAttachments[0].loadAction = targets == nil && (seeded || backdrop != nil) ? .load : .clear
        pass.colorAttachments[0].storeAction = targets == nil ? .store : .multisampleResolve
        if targets != nil { pass.colorAttachments[0].resolveTexture = output }
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        if let lighting {
            pass.colorAttachments[0].texture = lighting
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .dontCare
            pass.colorAttachments[1].texture = output
            pass.colorAttachments[1].loadAction = backdrop == nil ? .clear : .load
            pass.colorAttachments[1].storeAction = .store
            pass.colorAttachments[1].clearColor = MTLClearColorMake(0, 0, 0, 0)
        }
        pass.depthAttachment.texture = z
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        // Keep the original path for batches that already fit. Even when
        // minifying, bound source work as well as actual GPU allocations.
        let mirrorPlane = camera != nil && draws.contains(where: { $0.reflected })
            ? draws.first(where: { $0.program?.reflection == true })?.transform.columns.3.y : nil
        let mirrorScale = min(1, 1024 / max(size.width, size.height))
        let mirrorSize = CGSize(width: max(1, (size.width * mirrorScale).rounded()),
                                height: max(1, (size.height * mirrorScale).rounded()))
        let mirrorPixels = mirrorPlane == nil ? 0 : 2 * Int(mirrorSize.width * mirrorSize.height)
        var sourcePixels = mirrorPixels + (needsReflection ? 1_024 * 1_024 : 0)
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
        var pixels = mirrorPixels
        var cached = [UploadKey: MTLTexture]()
        var pending = [UploadKey: (source: CIImage, texture: MTLTexture)]()
        var pendingPixels = 0
        func upload(_ input: CIImage, projected: CGSize? = nil, normal: Bool = false,
                    albedo: Bool = false, channels: Bool = false,
                    source: MTLTexture? = nil, scale: Double = 1, alphaOnly: Bool = false,
                    planeSize: CGSize? = nil) throws -> MTLTexture {
            var bounds = input.extent.integral
            let size = Self.uploadSize(bounds.size, projected: compact ? projected : nil)
            let full = planeSize ?? size
            let wantsMips = albedo && (projected.map { full.width > $0.width || full.height > $0.height } ?? true)
            // Charge the original pyramid even on a hit. Later layers see
            // exactly the same filtering budget with and without caching.
            let mipmapped = wantsMips && (planeSize == nil || sampling.reservePyramid(for: full))
            let key = UploadKey(source: ObjectIdentifier(input), width: Int(size.width), height: Int(size.height),
                                normal: normal, mipmapped: mipmapped, channels: channels,
                                alphaOnly: alphaOnly, linearPlane: planeSize != nil)
            if let existing = cached[key] { return existing }
            pixels += key.width * key.height
            guard pixels <= Self.uploadLimit else { throw SceneDrawingError.budget("model texture samples") }
            let retain = planeSize != nil || channels || (camera == nil && !albedo && input.cgImage != nil)
            if retain, let map = maps[key] {
                reusedPixels += key.width * key.height
                cached[key] = map.texture
                return map.texture
            }
            var image = input
            if size != bounds.size {
                let centered = input.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                let scale = CGAffineTransform(scaleX: size.width / bounds.width, y: size.height / bounds.height)
                bounds = CGRect(origin: .zero, size: size)
                image = sampling.place(centered, by: scale, croppedTo: bounds)
            }
            // Normal and mask maps use encoded sRGB components. A decoded
            // premultiplied byte map can keep that representation verbatim.
            let byteMap = channels || (normal && retain && SpritePass.uploadFormat(input) == .rgba8Unorm)
            let format: MTLPixelFormat = alphaOnly ? .r8Unorm : (byteMap ? .rgba8Unorm : .rgba16Float)
            let result = try texture(size, format, [.shaderRead, .shaderWrite, .renderTarget],
                                     mipmapped: mipmapped && (planeSize != nil || sampling.reservePyramid(for: size)),
                                     transient: !retain && source != nil && transfer != nil)
            if alphaOnly {
                // Non-reflective material masks use only their coverage.
                // Store alpha in linear red, preserving all eight bits.
                let coverage = image.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
                context.render(coverage, to: result, commandBuffer: buffer, bounds: bounds, colorSpace: linear)
            } else if channels {
                let target = CIRenderDestination(mtlTexture: result, commandBuffer: buffer)
                target.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
                target.alphaMode = .unpremultiplied
                try context.startTask(toRender: image, from: bounds, to: target, at: .zero)
            } else {
                let converted = source.flatMap { transfer?.linearize($0, to: result, scale: scale, in: buffer) }
                if converted != true {
                    context.render(image, to: result, commandBuffer: buffer, bounds: bounds,
                                   colorSpace: normal ? (CGColorSpace(name: CGColorSpace.sRGB) ?? linear) : outputColor)
                }
            }
            if result.mipmapLevelCount > 1 {
                guard let blit = buffer.makeBlitCommandEncoder() else { throw SceneDrawingError.invalid("mesh mips") }
                blit.generateMipmaps(for: result)
                blit.endEncoding()
            }
            // Count actual storage, including alignment and mip levels.
            let units = (result.allocatedSize + 3) / 4
            if retain, maps.count + pending.count < 128, mapPixels + pendingPixels + units <= 16_777_216 {
                pending[key] = (input, result)
                pendingPixels += units
            }
            cached[key] = result
            return result
        }
        func projectedSize(_ draw: MeshDraw) -> CGSize? {
            guard imageViewport == nil, camera == nil, imagePlanes.indices.contains(draw.index), let span = imagePlanes[draw.index],
                  draw.posedVertices == nil else { return nil }
            let (x, y, _, origin) = draw.transform.columns
            if draw.perspective && (x.z != 0 || y.z != 0) { return nil }
            let w = draw.perspective ? 1 - origin.z / Float(focalLength) : 1
            guard w > 0 else { return nil }
            return CGSize(width: span.width * CGFloat(hypot(x.x, x.y) / w),
                          height: span.height * CGFloat(hypot(y.x, y.y) / w))
        }
        let inputs = try draws.map { draw in
            if draw.program != nil {
                let base = try upload(draw.color, albedo: true, channels: true)
                let rest = try [draw.normals, draw.emissive, draw.mask].map { map in
                    try map.map { try upload($0, albedo: true, channels: true) } ?? base
                }
                return [base] + rest + [base]
            }
            let projected = projectedSize(draw)
            if flat, !compact, let texture = draw.surfaceTexture {
                // Read the previous compute encoder's output directly. It
                // already contains the fitted, premultiplied layer.
                pixels += texture.width * texture.height
                reusedPixels += texture.width * texture.height
                guard pixels <= Self.uploadLimit else { throw SceneDrawingError.budget("model texture samples") }
                return Array(repeating: texture, count: 5)
            }
            let base: MTLTexture
            if !compact, draw.displayOpacity != nil, let texture = draw.surfaceTexture {
                let count = texture.width * texture.height
                pixels += count
                reusedPixels += count
                guard pixels <= Self.uploadLimit else { throw SceneDrawingError.budget("model texture samples") }
                base = texture
            } else if !compact, let plane = draw.linearPlane {
                base = try upload(plane.image, projected: projected, albedo: true, planeSize: draw.color.extent.size)
            } else {
                base = try upload(draw.color, projected: projected, albedo: !draw.fittedColor,
                                  source: compact ? nil : draw.surfaceTexture)
            }
            return try [base, draw.normals.map { try upload($0, projected: projected, normal: true,
                                                  channels: draw.normalEncoding > 1) } ?? base,
                        draw.emissive.map { try upload($0, projected: projected) } ?? base,
                        draw.mask.map { try upload($0, projected: projected, normal: true,
                                               alphaOnly: draw.reflection == 0 && !compact && camera == nil &&
                                                   $0.cgImage != nil && SpritePass.uploadFormat($0) == .rgba8Unorm) } ?? base,
                        draw.lightMap.map { try upload($0) } ?? base]
        }
        let reflection: MTLTexture?
        if needsReflection {
            let downscale = min(1, 1024 / max(size.width, size.height))
            reflection = try upload(background.transformed(by: CGAffineTransform(scaleX: downscale, y: downscale)),
                                    source: stream.texture(for: background), scale: downscale)
        } else {
            reflection = nil
        }
        var lightBuffer = lights
        if lights.isEmpty {
            lightBuffer.append(MeshLight(positionAndKind: .zero, colorAndRange: .zero,
                                         directionAndCone: .zero, effects: .zero))
        }
        let exhausts = draws.filter { $0.program?.id == 6 }.prefix(3)
        let shadowLights = lights.indices.filter { index in
            let light = lights[index]
            return light.effects.x > 0 && max(light.colorAndRange.x, light.colorAndRange.y, light.colorAndRange.z) > 0
        }
        guard shadowLights.count <= 4 else { throw SceneDrawingError.budget("shadow lights") }
        var shadowTexture: MTLTexture?
        var shadowClip = matrix_identity_float4x4
        var shadowInfo = SIMD4<Float>.zero
        var mirror: MTLTexture?
        func encode(_ draw: MeshDraw, textures: [MTLTexture], shadow: MeshLight?,
                    encoder: MTLRenderCommandEncoder, reflected: Bool) throws {
            guard let mesh = geometry[draw.index],
                  let vertices = draw.posedVertices == nil && mesh.indexCount == nil ? mesh.storage : poses[draw.index]
            else {
                throw SceneDrawingError.invalid("missing mesh")
            }
            let count = mesh.indexCount ?? mesh.vertexCount
            let range = draw.vertexRange ?? 0..<count
            guard range.lowerBound >= 0, range.upperBound <= count, !range.isEmpty,
                  range.lowerBound.isMultiple(of: 3), range.count.isMultiple(of: 3) else {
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
                maps: SIMD4(draw.lightMap == nil ? 0 : 1, draw.detailInAlpha ? 1 : 0, draw.secondUV ? 1 : 0, draw.tileColor ? 1 : 0),
                projection: SIMD4(Float(draw.cameraShift.x), Float(draw.cameraShift.y),
                                  draw.imageLighting.rawValue, draw.tileNormals ? 1 : 0),
                flags: SIMD4(draw.normalEncoding, draw.emissive == nil ? 0 : 1, 0, Float(draw.reflection))
            )
            if let imageViewport {
                // Local image effects need the light evaluated in scene space
                // while retaining the original artwork's entire UV domain.
                uniforms.eye.x = Float(imageViewport.width / 2)
                uniforms.eye.y = Float(imageViewport.height / 2)
                uniforms.viewport.w = -1
            }
            if draw.mask != nil, textures[3].pixelFormat == .r8Unorm { uniforms.specular.w = 2 }
            if reflected, let y = mirrorPlane {
                var flip = simd_float4x4(diagonal: SIMD4<Float>(1, -1, 1, 1))
                flip.columns.3.y = 2 * y
                uniforms.camera = uniforms.camera * flip
                uniforms.eye.y = 2 * y - uniforms.eye.y
                uniforms.viewport.x = Float(mirrorSize.width)
                uniforms.viewport.y = Float(mirrorSize.height)
            }
            // Compact uploads already include opacity and linearization.
            // Scroll still applies to the downsampled artwork in either path.
            if !compact, let opacity = draw.displayOpacity { uniforms.modulation.w = opacity }
            if !compact, let uv = draw.linearPlane?.uv ?? draw.scrollUV { uniforms.controls.0[3] = uv }
            if let scroll = draw.scroll {
                uniforms.modulation.x = scroll.phase.x
                uniforms.modulation.y = scroll.phase.y
                uniforms.modulation.z = 1
                if let rows = scroll.projection {
                    uniforms.modulation.z = 2
                    uniforms.controls.0[0] = rows.0
                    uniforms.controls.0[1] = rows.1
                    uniforms.controls.0[2] = rows.2
                }
            }
            if flat { uniforms.playback.z = 1 }
            if draw.imageState != nil && !draw.lighting { uniforms.playback.w = 1 }
            if let program = draw.program, shadow == nil {
                uniforms.playback = SIMD4(Float(time.truncatingRemainder(dividingBy: 432_000)), Float(program.id),
                                          reflected || encoded != nil ? 1 : 0, 0)
                uniforms.modulation = draw.modulation
                uniforms.sky = SIMD4<Float>(sky)
                if let light = lights.first {
                    uniforms.lightPosition = light.positionAndKind
                    uniforms.lightColor = light.colorAndRange
                }
                // Playback supplies 64 left bands followed by 64 right.
                let stride = spectrum.count >= 64 ? 4 : 1
                for i in 0..<min(16, spectrum.count / stride) {
                    var sum: Float = 0
                    for bin in spectrum[(i * stride)..<((i + 1) * stride)] where bin.isFinite {
                        sum += min(1, max(0, bin))
                    }
                    uniforms.spectrum[i / 4][i % 4] = sum / Float(stride)
                }
                for (i, track) in program.controls.enumerated() {
                    let v = SIMD4<Float>(track.at(time))
                    switch i {
                    case 0..<4: uniforms.controls.0[i] = v
                    case 4..<8: uniforms.controls.1[i-4] = v
                    default: uniforms.controls.2[i-8] = v
                    }
                }
                if program.id == 5 {
                    for (i, nozzle) in exhausts.enumerated() { uniforms.controls.0[i+1] = nozzle.transform.columns.3 }
                }
            }
            if let shadow {
                uniforms.flags.z = shadow.effects.x
                uniforms.shadow = shadow.positionAndKind
                uniforms.lightColor = shadow.colorAndRange
                uniforms.lightPosition = shadow.directionAndCone
                uniforms.shadowInfo = SIMD4(shadow.effects.z, shadow.effects.w,
                                             shadow.falloffAndScale.y, shadow.falloffAndScale.z)
                if shadow.positionAndKind.w == 0 {
                    uniforms.shadow = shadow.directionAndCone
                    uniforms.shadow.w = 0
                }
            } else {
                uniforms.shadowClip = shadowClip
                uniforms.shadowInfo = shadowInfo
            }
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
            if !reflected, draw.program?.reflection == true, let mirror {
                encoder.setFragmentTexture(mirror, index: 1)
            }
            encoder.setFragmentTexture(reflection ?? textures[0], index: 5)
            encoder.setFragmentTexture(shadowTexture ?? textures[0], index: 6)
            if mesh.indexCount != nil {
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint16,
                                              indexBuffer: mesh.storage,
                                              indexBufferOffset: range.lowerBound * MemoryLayout<UInt16>.stride)
            } else {
                encoder.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
            }
        }
        if draws.contains(where: { $0.lighting && $0.program == nil }),
           let index = shadowLights.first(where: { lights[$0].positionAndKind.w == 0 }),
           let map = MeshShadowMap(draws: draws, bounds: shadowBounds, light: lights[index], size: size) {
            pixels += map.side * map.side
            guard pixels <= Self.uploadLimit else { throw SceneDrawingError.budget("model texture samples") }
            if shadowPipeline == nil { shadowPipeline = try MeshShadowMap.pipeline(device, shadowLibrary) }
            let target = try texture(CGSize(width: map.side, height: map.side), .r16Float, [.renderTarget, .shaderRead])
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[0].clearColor = MTLClearColorMake(1, 1, 1, 1)
            guard let shadowPipeline, let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                throw SceneDrawingError.invalid("shadow map")
            }
            defer { encoder.endEncoding() }
            shadowClip = map.clip
            encoder.setRenderPipelineState(shadowPipeline)
            for (draw, textures) in zip(draws, inputs) where draw.isShadowCaster {
                try encode(draw, textures: textures, shadow: nil, encoder: encoder, reflected: false)
            }
            shadowTexture = target
            shadowInfo = SIMD4(Float(index + 1), lights[index].effects.x, 1 / Float(map.side), map.bias)
        }
        // Preserve layer order. Within each model draw opaque submeshes
        // before glass so the color behind a transparent front face exists.
        var ordered = [Int]()
        var start = 0
        while start < draws.count {
            var end = start + 1
            while end < draws.count && draws[end].index == draws[start].index { end += 1 }
            for translucent in [false, true] {
                ordered.append(contentsOf: (start..<end).filter { (draws[$0].program?.translucent ?? false) == translucent })
            }
            start = end
        }
        func encodePass(_ descriptor: MTLRenderPassDescriptor, reflected: Bool) throws {
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                throw SceneDrawingError.invalid("mesh pass")
            }
            defer { encoder.endEncoding() }
            if !reflected && region.size != size {
                encoder.setViewport(MTLViewport(originX: -region.minX, originY: -region.minY,
                                                width: size.width, height: size.height, znear: 0, zfar: 1))
            }
            let msaa = !reflected && targets != nil ? coverage : nil
            if let msaa, let background = targets?.background {
                encoder.setRenderPipelineState(msaa.seed)
                encoder.setFragmentTexture(background, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            let surface = tile?.surface ?? msaa?.surface ?? pipeline
            let additive = msaa?.additive ?? additivePipeline
            encoder.setRenderPipelineState(surface)
            encoder.setFrontFacing(reflected ? .counterClockwise : .clockwise)
            lightBuffer.withUnsafeBytes { bytes in
                encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 1)
            }
            if !reflected {
                for index in shadowLights {
                    for (draw, textures) in zip(draws, inputs) where draw.isShadowCaster {
                        try encode(draw, textures: textures, shadow: lights[index], encoder: encoder, reflected: false)
                    }
                }
            }
            for index in ordered {
                let draw = draws[index], textures = inputs[index]
                if reflected && (!draw.reflected || draw.program?.reflection == true) { continue }
                encoder.setRenderPipelineState(draw.additive ? additive : surface)
                let test = draw.program?.testsDepth ?? draw.imageState?.testsDepth ?? true
                let write = draw.program?.writesDepth ?? draw.imageState?.writesDepth ?? true
                encoder.setDepthStencilState(test ? (write ? depth : readOnlyDepth) : (write ? writeOnlyDepth : disabledDepth))
                encoder.setCullMode(draw.program?.cullsBack == true ? .back : .none)
                try encode(draw, textures: textures, shadow: nil, encoder: encoder, reflected: reflected)
            }
            if let tile {
                encoder.setDepthStencilState(disabledDepth)
                encoder.setRenderPipelineState(tile.resolve)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }
        if mirrorPlane != nil {
            // One non-recursive, bounded pass in the same command buffer.
            // Only explicitly reflected objects contribute to the horizontal plane.
            let descriptor = MTLRenderPassDescriptor()
            mirror = try texture(mirrorSize, .rgba16Float, [.renderTarget, .shaderRead])
            descriptor.colorAttachments[0].texture = mirror
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.depthAttachment.texture = try texture(mirrorSize, .depth32Float, .renderTarget)
            descriptor.depthAttachment.loadAction = .clear
            descriptor.depthAttachment.clearDepth = 1
            descriptor.depthAttachment.storeAction = .dontCare
            try encodePass(descriptor, reflected: true)
        }
        try encodePass(pass, reflected: false)
        // Convert after depth testing and blending to preserve linear lighting
        // across overlapping triangles. The next SDR draw can reuse its canvas.
        var displaySpace = encoded
        if let transfer, let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
           tile != nil || transfer.display(output, in: buffer) { displaySpace = space }
        try stream.submit(buffer, pixels: pixels + output.width * output.height - reusedPixels)
        guard let image = CIImage(mtlTexture: output, options: [.colorSpace: displaySpace ?? outputColor]) else {
            throw SceneDrawingError.invalid("Metal mesh output")
        }
        if !pending.isEmpty {
            maps.merge(pending) { old, _ in old }
            mapPixels += pendingPixels
        }
        colorAttachment = displaySpace != nil && backdrop == nil ? output : nil
        if backdrop != nil { stream.registerCanvas(image, texture: output) }
        if region.origin == .zero { return image }
        return image.transformed(by: CGAffineTransform(translationX: region.minX, y: region.minY))
    }

    // Only this fixed application source is compiled. No project-supplied code,
    // preprocessor options or shader names are interpolated into the library.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    // An additive batch needs the previous canvas in every sample. The
    // resolve destination cannot also be our input texture.
    vertex float4 meshSeedVertex(uint id [[vertex_id]]) {
        return float4(id == 1 ? 3.0f : -1.0f, id == 2 ? 3.0f : -1.0f, 0.0f, 1.0f);
    }
    fragment half4 meshSeedFragment(float4 p [[position]], texture2d<half, access::read> image [[texture(0)]]) {
        return image.read(uint2(p.xy));
    }
    struct Vertex { float4 point, normal, uv; };
    struct Params {
        float4x4 model, camera;
        float4 eye, viewport, ambient, surface, specular, emission, maps, projection, flags, shadow;
        float4x4 shadowClip;
        float4 shadowInfo;
        float time, program, displayOutput, unlitImage;
        float4 modulation, sky, lightPosition, lightColor;
        float spectrum[16];
        float4 controls[12];
    };
    \(SceneLightVolume.shader)
    struct Raster {
        float4 clip [[position]];
        float3 world;
        float3 normal;
        float2 uv;
        float2 lightUV;
        float coverage;
        float3 local;
        float4 extra;
    };
    \(MeshShadowMap.shader)
    /* MATERIALS */
    vertex Raster projectMesh(uint id [[vertex_id]], device const Vertex *vertices [[buffer(0)]],
                              constant Params &p [[buffer(1)]]) {
        Vertex v = vertices[id];
        float3 world = (p.model * v.point).xyz;
        if (p.flags.z > 0) {
            float3 light = p.shadow.w > 0 ? p.shadow.xyz - (world - float3(p.projection.xy,0)) : p.shadow.xyz;
            if (p.shadow.w == 0) light.xy /= p.shadowInfo.zw;
            if (light.z <= 0.0001 || world.z <= 0) return {float4(0,0,-1,1), world, v.normal.xyz, v.uv.xy, v.uv.zw, 0};
            world.xy -= light.xy * world.z / light.z;
            world.z = 0;
        }
        float2 normalized = p.viewport.w < 0 ? v.uv.xy * 2.0 - 1.0 : world.xy * 2.0 / p.viewport.xy - 1.0;
        float3 a = p.model[0].xyz, b = p.model[1].xyz, c = p.model[2].xyz;
        float3x3 normalMatrix(cross(b,c), cross(c,a), cross(a,b));
        float3 n = normalize(normalMatrix * v.normal.xyz) * sign(dot(a, cross(b,c)));
        float w = p.viewport.w > 0 ? 1.0 - world.z / p.viewport.z : 1.0;
        float depth = p.viewport.w > 0 ? w - 0.1 / p.viewport.z : 0.5 - world.z / 200000.0;
        float4 clip = p.eye.w > 0 ? p.camera * float4(world, 1) : float4(normalized.x, -normalized.y, depth, w);
        // Camera movement affects projection, never the light-to-surface vector.
        world.xy -= p.projection.xy;
        Raster f = {clip, world, n, v.uv.xy, v.uv.zw, 1 - v.normal.w, v.point.xyz, float4(0)};
    #if MESH_PROGRAMS
        int code = int(p.program);
        if (code >= 40) synthVertex(code, v, p, f);
        else if (code >= 20) molecularVertex(code, v, p, f);
        else if (code > 0) vehicleVertex(code, v, p, f);
    #endif
        return f;
    }

    // Specialize the same lighting math for dielectric SDR planes. The
    // general function remains available for volumes, shadow maps and 3D.
    constant bool imagePass [[function_constant(0)]];
    constant bool simpleImages = is_function_constant_defined(imagePass) ? imagePass : false;
    fragment float4 shadeSurface(Raster f [[stage_in]], constant Params &p [[buffer(0)]],
                                 constant Light *lights [[buffer(1)]], texture2d<float> albedo [[texture(0)]],
                                 texture2d<float> normals [[texture(1)]], texture2d<float> emission [[texture(2)]],
                                 texture2d<float> mask [[texture(3)]], texture2d<float> lightMap [[texture(4)]],
                                 texture2d<float> background [[texture(5)]],
                                 texture2d<float> shadowDepth [[texture(6)]]) {
    #if MESH_PROGRAMS
        int code = int(p.program);
        if (!simpleImages && code > 0) {
            float4 value;
            if (code >= 40) value = synthColor(code, f, p, albedo, normals, emission, mask);
            else if (code >= 20) value = molecularColor(code, f, p, albedo, normals, emission, mask);
            else value = vehicleColor(code, f, p, albedo, normals, emission, mask);
            value *= p.modulation;
            if (!all(isfinite(value))) discard_fragment();
            float opacity = saturate(value.a * f.coverage);
            if (opacity < 0.0001f) discard_fragment();
            float3 rgb = clamp(value.rgb, 0.0f, 64.0f);
            if (p.displayOutput > 0) return float4(rgb * opacity, opacity);
            float3 linear = select(pow((rgb + 0.055f) / 1.055f, float3(2.4f)), rgb / 12.92f, rgb <= 0.04045f);
            return float4(linear * opacity, opacity);
        }
    #endif
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr sampler albedoSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
        // Repeating model surfaces often span several tiles. Use sampler
        // addressing so derivatives and bilinear taps survive a tile seam.
        constexpr sampler tiled(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
        float2 sampleUV = f.uv;
        if (p.modulation.z == 2) {
            float3 q = float3(sampleUV.x, 1 - sampleUV.y, 1);
            float z = dot(p.controls[2].yzw, q);
            if (z <= 1e-6f) discard_fragment();
            sampleUV = float2(dot(p.controls[0].yzw, q), dot(p.controls[1].yzw, q)) / z;
            if (!all(isfinite(sampleUV)) || any(sampleUV < 0) || any(sampleUV > 1)) discard_fragment();
            sampleUV.y = 1 - sampleUV.y;
        }
        float4 texel;
        if (p.program == 0 && p.controls[3].x > 0) {
            float2 uv = p.modulation.z > 0 ? fract(sampleUV + p.modulation.xy) : f.uv;
            uv = uv * p.controls[3].xy + p.controls[3].zw;
            texel = p.modulation.z > 0 ? albedo.sample(tiled, uv) : albedo.sample(albedoSampler, uv);
            if (any(uv < 0) || any(uv > 1)) texel = float4(0);
        } else {
            texel = p.modulation.z > 0 ? albedo.sample(tiled, sampleUV + p.modulation.xy)
                  : p.maps.w > 0 ? albedo.sample(tiled, f.uv) : albedo.sample(albedoSampler, f.uv);
        }
        if (p.modulation.w > 0) texel *= p.modulation.w;
        float3 dx = dfdx(f.world), dy = dfdy(f.world);
        float2 du = dfdx(f.uv), dv = dfdy(f.uv);
        float opacity = (p.maps.y > 0 ? 1.0f : texel.a) * f.coverage;
        float detail = p.maps.y > 0 ? texel.a : 1.0f;
        if (opacity < 0.0001) discard_fragment();
        if (!simpleImages && p.flags.z > 0) {
            float strength = p.flags.z;
            if (p.shadow.w > 0) {
                float3 delta = p.shadow.xyz - f.world;
                delta.xy *= p.shadowInfo.zw;
                float d = max(0.0001f, length(delta));
                float range = saturate(1 - d / p.lightColor.w);
                if (range == 0) discard_fragment();
                strength *= pow(range, p.shadowInfo.x);
                if (p.shadow.w == 2) {
                    float alignment = dot(delta / d, p.lightPosition.xyz);
                    strength *= p.shadowInfo.y > p.lightPosition.w ?
                        smoothstep(p.lightPosition.w, p.shadowInfo.y, alignment) : step(p.lightPosition.w, alignment);
                }
            }
            return float4(0, 0, 0, opacity * strength);
        }
        if (!simpleImages && p.displayOutput > 0 && p.program == 0) return float4(texel.rgb * f.coverage, opacity);
        float3 base = texel.rgb / max(texel.a, 0.0001);
        bool imageLight = simpleImages || (p.projection.z > 0 && p.surface.w > 0);
        // Flat image lighting operates on authored color values. The shared
        // render target and 3D materials use linear light.
        if (imageLight && p.modulation.w == 0) {
            base = select(1.055f * pow(max(base, 0.0f), float3(1.0f / 2.4f)) - 0.055f,
                          12.92f * base, base <= 0.0031308f);
        }
        // The generic image material packs its reflection and emission
        // controls into a single map. CI renders premultiplied RGBA.
        float4 controls = p.specular.w > 0 ? mask.sample(linearSampler, f.uv) : float4(1);
        if (p.specular.w == 2) controls.a = controls.r;
        float reflectedWeight = saturate(controls.b / max(controls.a, 0.0001f));
        float3 n = normalize(f.normal);
        if (p.flags.x > 0) {
            float3 tangent = dx * dv.y - dy * du.y;
            float det = du.x * dv.y - du.y * dv.x;
            if (abs(det) > 1e-12 && length(tangent) > 1e-12) {
                tangent = normalize(tangent) * sign(det);
                float3 bitangent = normalize(cross(n, tangent));
                float4 mapped = p.projection.w > 0 ? normals.sample(tiled, f.uv) : normals.sample(linearSampler, f.uv);
                float3 local = mapped.xyz * 2.0 - 1.0;
                if (p.flags.x > 1) {
                    // Packed maps are sampled unpremultiplied. Their alpha is
                    // a slope, not surface coverage. Rebuild the positive Z.
                    float2 slopes = (p.flags.x == 2 ? mapped.ag : mapped.ra) * 2 - 1;
                    local = float3(slopes, sqrt(saturate(1 - dot(slopes, slopes))));
                    if (dot(bitangent, (dy * du.x - dx * dv.x) * sign(det)) < 0) bitangent = -bitangent;
                }
                n = normalize(float3x3(tangent, bitangent, n) * local);
            }
        }
        // Both earlier image materials use parallel orthographic view rays.
        bool fourLights = !simpleImages && imageLight && p.projection.z == 3;
        bool inverseSquare = !simpleImages && imageLight && p.projection.z == 4;
        float3 view = imageLight && p.projection.z >= 2 ? float3(0,0,1) : normalize(p.eye.xyz - f.world);
        float roughness = clamp(p.surface.x, 0.04, 1.0);
        float metalness = simpleImages ? 0 : saturate(p.surface.y);
        float3 indirect = !simpleImages && p.maps.x > 0 ? lightMap.sample(linearSampler, p.maps.z > 0 ? f.lightUV : f.uv).rgb
                                       : p.ambient.xyz;
        // In lit world models the light map masks the direct lighting too.
        // Preserve its baked contribution for metal, which has no diffuse
        // lobe. A scene without lights still uses the map on its own.
        bool baked = !simpleImages && p.eye.w > 0 && p.maps.x > 0 && p.ambient.w > 0 && p.surface.w > 0;
        float3 result = p.surface.w > 0 ? base * (baked ? p.ambient.rgb + metalness : indirect) : base;
        float3 ambientColor = result;
        int lightCount = fourLights ? min(4, int(p.ambient.w)) : int(p.ambient.w);
        for (int i = 0; i < lightCount && p.surface.w > 0; ++i) {
            Light light = lights[i];
            float3 direction = light.directionCone.xyz;
            float weight = 1;
            if (light.positionKind.w > 0) {
                float3 delta = light.positionKind.xyz - f.world;
                delta.xy *= light.falloffAndScale.yz;
                if (light.positionKind.w == 3) {
                    // Apply the tube anchor after undoing camera magnification.
                    // A size-only tube spans [-0.5, 0.5], a control point [0, 1].
                    float3 segment = light.directionCone.xyz;
                    float anchor = light.falloffAndScale.w;
                    float along = -dot(delta, segment) / max(1e-6f, dot(segment, segment));
                    delta += segment * clamp(along, -anchor, 1.0f - anchor);
                }
                float dist = max(length(delta), 0.0001);
                direction = delta / dist;
                if (simpleImages && dist >= light.colorRange.w) continue;
                float cone = light.positionKind.w == 2 ? lightCone(light, direction) : 1;
                if (simpleImages && cone == 0) continue;
                float distanceRatio = dist / light.colorRange.w;
                if (inverseSquare || (fourLights && light.positionKind.w == 1)) {
                    // genericimage3 uses radius as a reference distance, so
                    // off-canvas lights can reach beyond it. Bound the peak
                    // near the source. Only genericimage2 fades out at radius.
                    float r2 = distanceRatio * distanceRatio;
                    float window = fourLights ? saturate(1 - r2 * r2) : 1;
                    weight = window * window / max(r2, 1.0f / 64.0f);
                } else {
                    float range = saturate(1 - distanceRatio);
                    weight = range > 0 ? pow(range, light.effects.z) : 0;
                }
                weight *= cone;
                if (!simpleImages && light.effects.y > 0) {
                    float3 ray = p.viewport.w > 0 ? view : float3(0,0,1);
                    result += lightVolume(light, delta, ray, length(p.eye.xyz - f.world));
                }
            }
            float cosine = saturate(dot(direction, n));
            if (cosine == 0 || weight == 0) continue;
            if (!simpleImages && i + 1 == int(p.shadowInfo.x)) {
                weight *= shadowVisibility(shadowDepth, f.world, cosine, p);
            }
            float3 h = (view + direction) / max(length(view + direction), 0.0001f);
            float spec = pow(saturate(dot(n, h)), max(2.0f, 2.0f / (roughness * roughness) - 2.0f));
            float3 reflectance = mix(float3(0.04), base, metalness);
            float3 fresnel = reflectance + (1 - reflectance) * pow(1.0f - saturate(dot(view, h)), 5.0f);
            float3 diffuse = base * (1 - metalness);
            if (imageLight) {
                // Schlick-GGX masking for direct lights. Cancel both cosines
                // analytically to keep the highlight finite at grazing angles.
                float a2 = powr(roughness, 4.0f);
                float nh = saturate(dot(n,h)), nv = saturate(dot(n,view));
                float d = nh * nh * (a2 - 1) + 1;
                float k = (roughness + 1) * (roughness + 1) * 0.125f;
                float masking = (k + (1 - k) * nv) * (k + (1 - k) * cosine);
                spec = a2 / max(4 * M_PI_F * d * d * masking, 1e-8f);
                diffuse *= (1 - fresnel) / M_PI_F;
            }
            result += (diffuse + fresnel * spec * p.specular.rgb * detail) * light.colorRange.xyz * (cosine * weight);
        }
        if (baked) result *= indirect;
        float3 glow = p.flags.y > 0 ? emission.sample(linearSampler, f.uv).rgb : base;
        glow *= p.emission.rgb * p.surface.z * controls.a;
        if (imageLight) {
            // The packed emission mask sets a floor for direct illumination.
            // Ambient is independent and contributes once to either result.
            if (p.specular.w > 0 && p.flags.y == 0 && !baked) result = max(result, ambientColor + glow);
            else result += glow;
            result = select(pow((max(result, 0.0f) + 0.055f) / 1.055f, float3(2.4f)),
                            result / 12.92f, result <= 0.04045f);
        }
        if (!simpleImages && p.flags.w > 0) {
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
            float gain = max(1.0f, amount);
            if (p.unlitImage > 0) {
                // An unlit metallic image still tints reflected light. Its
                // premultiplied colour keeps translucent artwork from
                // reflecting the scene like an opaque silver surface.
                sampleColor *= mix(float3(1.0f), texel.rgb, metalness);
                // Brightening a reflection must not expand its painted mask.
                amount = saturate(p.flags.w) * reflectedWeight * detail;
                gain = max(1.0f, p.flags.w);
            }
            result = mix(result, sampleColor * p.specular.rgb * gain,
                         saturate(amount * (1 - 0.5 * roughness)));
        }
        if (!imageLight) result += glow;
        return float4(min(max(result, 0.0f), 256.0f) * opacity, opacity);
    }
    """
}
