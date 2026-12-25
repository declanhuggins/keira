// SPDX-License-Identifier: MIT

import Foundation
import simd

/// MDLV positions are in layer space. A rigged image's bounds generally cover
/// only the painted part of the texture, so its geometry must stay unscaled.
final class ScenePuppet {
    let mesh: SceneMesh
    let surfaces: [(path: String, range: Range<Int>)]
    let secondUV: Bool
    var material: String { surfaces.first?.path ?? "" }
    var isRigged: Bool { !bones.isEmpty }
    var isStatic: Bool { layers.isEmpty && !scriptedBones }
    let scriptedBones: Bool
    var boneEdits = ScriptBoneMotion()
    var boneCount: Int { bones.count }
    func boneIndex(_ name: String) -> Int? { bones.firstIndex { $0.name == name } }

    private let bones: [PuppetBone]
    private let attachments: [String: PuppetModel.Attachment]
    private let vertices: [PuppetVertex]
    private let indices: [UInt16]
    private let layers: [AnimationLayer]

    init(data: Data, object: Object, bindings: Bindings) throws {
        let model = try PuppetModel.decode(data)
        mesh = model.mesh
        secondUV = model.secondUV
        let selection = try bindings.scalar(object, "skin")
        guard let variant = Int(exactly: selection), model.surfaces.allSatisfy({ $0.variants.indices.contains(variant) }) else {
            throw SceneDrawingError.invalid("MDLV skin selection")
        }
        surfaces = model.surfaces.map { ($0.variants[variant], $0.range) }
        bones = model.bones
        scriptedBones = !model.bones.isEmpty && bindings.controlsBones
        attachments = model.attachments
        vertices = model.vertices
        indices = model.indices
        let definitions = try object.objects("animationlayers", limit: 64)
        var layers: [AnimationLayer] = []
        var setup = [PuppetPose?](repeating: nil, count: bones.count)
        for definition in definitions {
            let visible = try bindings.track(definition, "visible", .white)
            if visible.isConstant, visible.at(0).x == 0 { continue }
            let blend = try bindings.track(definition, "blend", .white)
            if blend.isConstant, blend.at(0).x == 0 { continue }
            let raw = try bindings.scalar(definition, "animation", -1)
            guard let id = Int(exactly: raw), var clip = model.clips[id] else {
                throw SceneDrawingError.invalid("puppet animation reference")
            }
            try definition.rejectActive(["blendin", "blendout"])
            let rate = try bindings.track(definition, "rate", .white)
            try bindings.registerMarkers(clip, rate: rate, visible: visible, blend: blend)
            let additive = try bindings.scalar(definition, "additive") != 0
            // A second animation can repeat the first pose of another
            // limb for its entire duration. Suppress only an exact duplicate
            // of an always-active moving track. A distinct hold is a pose.
            let full = !additive && visible.isConstant && blend.isConstant && blend.at(0).x == 1
            for i in clip.tracks.indices where clip.tracks[i] != .excluded {
                let first = clip.samples[i * (clip.duration + 1)]
                if full, clip.tracks[i] == .held, setup[i] == first {
                    clip.tracks[i] = .excluded
                } else {
                    setup[i] = full && clip.tracks[i] == .moving ? first : nil
                }
            }
            layers.append(AnimationLayer(clip: clip, visible: visible, blend: blend,
                                         rate: rate, additive: additive))
        }
        self.layers = layers
    }

    private struct AnimationLayer {
        let clip: PuppetClip
        let visible: Track
        let blend: Track
        let rate: Track
        let additive: Bool
    }

    struct Pose {
        let world: [simd_float4x4]
        fileprivate let opacity: [Float]
    }

    func hasAttachment(_ name: String) -> Bool { attachments[name] != nil }

    func attachment(_ name: String, in pose: Pose) throws -> simd_float4x4 {
        guard let target = attachments[name], pose.world.indices.contains(target.bone) else {
            throw SceneDrawingError.invalid("puppet attachment reference")
        }
        // MDAT offsets are in the bone's local space. Applying the inverse
        // bind here would erase the parent bone's rest position.
        let result = pose.world[target.bone] * target.local
        guard result.puppetIsBounded else { throw SceneDrawingError.invalid("puppet attachment transform") }
        return result
    }

    /// Sample at absolute scene time so seeks and exported frames are
    /// independent of frame rate and of any previous render requests.
    func pose(at time: Double, scripted: Bool = true) throws -> Pose {
        guard time.isFinite else { throw SceneDrawingError.invalid("puppet clock") }
        var local = bones.map(\.rest)
        var opacity = [Float](repeating: 1, count: bones.count)
        // Additive clips may each carry the same placement for pieces
        // packed away from their bind positions. Apply that placement once,
        // then combine the motion relative to it. Only full-weight matching
        // keys qualify, so independent partial blends retain their weights.
        var setup = [PuppetPose?](repeating: nil, count: layers.count > 1 ? bones.count : 0)
        for layer in layers where layer.visible.at(time).x != 0 {
            let amount = Float(layer.blend.at(time).x.clamped(to: 0...4))
            guard amount > 0 else { continue }
            let frame = try layer.clip.frame(seconds: time * layer.rate.at(time).x)
            for i in local.indices {
                if !layer.clip.alpha.isEmpty {
                    let alpha = layer.clip.opacity(bone: i, frame: frame)
                    opacity[i] += (alpha - (layer.additive ? 1 : opacity[i])) * amount
                }
                guard layer.clip.tracks[i] != .excluded else { continue }
                let sample = layer.clip.sample(bone: i, frame: frame)
                if layer.additive {
                    var base = bones[i].rest
                    if amount == 1, !setup.isEmpty {
                        let first = layer.clip.samples[i * (layer.clip.duration + 1)]
                        if setup[i] == first { base = first }
                        setup[i] = first
                    }
                    local[i].add(sample, relativeTo: base, weight: amount)
                } else {
                    if !setup.isEmpty { setup[i] = nil }
                    local[i] = local[i].mixed(with: sample, weight: amount)
                }
            }
        }
        var world = [simd_float4x4]()
        world.reserveCapacity(bones.count)
        for (i, bone) in bones.enumerated() {
            let matrix = local[i].matrix
            var global = bone.parent < 0 ? matrix : world[bone.parent] * matrix
            if scripted && scriptedBones {
                boneEdits.apply(to: &global, bone: i, time: time)
            }
            guard global.puppetIsBounded else { throw SceneDrawingError.invalid("puppet transform") }
            world.append(global)
        }
        return Pose(world: world, opacity: opacity)
    }

    func vertices(at time: Double) throws -> [MeshVertex] {
        try vertices(in: pose(at: time))
    }

    /// Rigged models have a single, validated triangle list. Keep the expanded
    /// representation for sparse meshes where uploading unused vertices would
    /// cost more, and avoid the reserved all-ones UInt16 index.
    var indexedPose: (vertexCount: Int, indices: [UInt16])? {
        guard !isStatic, vertices.count < indices.count, vertices.count <= Int(UInt16.max) else { return nil }
        return (vertices.count, indices)
    }

    func vertices(in pose: Pose, indexed: Bool = false) throws -> [MeshVertex] {
        guard !isStatic else { return mesh.vertices }
        guard pose.world.count == bones.count, pose.opacity.count == bones.count else {
            throw SceneDrawingError.invalid("puppet pose")
        }
        let opacity = pose.opacity
        let skin = try bones.indices.map { i in
            let transform = pose.world[i] * bones[i].inverseBind
            guard transform.puppetIsBounded else { throw SceneDrawingError.invalid("puppet transform") }
            return transform
        }

        // Skin shared vertices once. No bone indices reach a GPU buffer.
        var projected: [MeshVertex] = []
        projected.reserveCapacity(vertices.count)
        for source in vertices {
            var position = SIMD4<Float>.zero
            var normal = SIMD4<Float>.zero
            var fade: Float = 0
            let input = source.vertex
            for j in 0..<4 where source.weights[j] > 0 {
                let bone = Int(source.joints[j])
                let m = skin[bone]
                position += (m * input.position) * source.weights[j]
                normal += (m * input.normal) * source.weights[j]
                fade += (1 - opacity[bone]) * source.weights[j]
            }
            guard simd_reduce_max(abs(position)) <= 10_000_000 else {
                throw SceneDrawingError.invalid("puppet position")
            }
            var result = input
            result.position = SIMD4(position.x, position.y, position.z, 1)
            if simd_length_squared(normal) > 1e-16 { result.normal = simd_normalize(normal) }
            // The mesh pipeline consumes the XYZ normal. Its fourth component
            // carries a fade amount, naturally zero on unanimated geometry.
            result.normal.w = min(1, max(0, fade))
            projected.append(result)
        }
        if indexed, indexedPose != nil { return projected }
        return indices.map { projected[Int($0)] }
    }
}

struct PuppetVertex {
    var vertex: MeshVertex
    let joints: SIMD4<UInt16>
    let weights: SIMD4<Float>
}

struct PuppetBone {
    let parent: Int
    let rest: PuppetPose
    let inverseBind: simd_float4x4
    var name = ""
}

extension simd_float4x4 {
    var puppetIsBounded: Bool {
        for i in 0..<4 {
            let column = self[i]
            guard all(abs(column) .<= SIMD4<Float>(repeating: 10_000_000)) else { return false }
        }
        return true
    }
}

struct PuppetPose: Equatable {
    var offset: SIMD3<Float>
    var rotation: simd_quatf
    var scale: SIMD3<Float>

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.offset == rhs.offset && lhs.rotation.vector == rhs.rotation.vector && lhs.scale == rhs.scale
    }

    init(matrix: simd_float4x4) throws {
        func xyz(_ i: Int) -> SIMD3<Float> {
            let v = matrix[i]
            return SIMD3(v.x, v.y, v.z)
        }
        let a = xyz(0), b = xyz(1), c = xyz(2)
        let sign: Float = simd_dot(simd_cross(a, b), c) < 0 ? -1 : 1
        let sizes = SIMD3(simd_length(a) * sign, simd_length(b), simd_length(c))
        guard simd_reduce_min(abs(sizes)) > 1e-6, matrix[0].w == 0, matrix[1].w == 0,
              matrix[2].w == 0, matrix[3].w == 1 else {
            throw SceneDrawingError.invalid("puppet bind matrix")
        }
        let axes = simd_float3x3(columns: (a / sizes.x, b / sizes.y, c / sizes.z))
        guard abs(simd_determinant(axes) - 1) < 0.001 else {
            throw SceneDrawingError.unsupported("sheared puppet bind matrix")
        }
        offset = xyz(3)
        rotation = simd_normalize(simd_quatf(axes))
        scale = sizes
    }

    init(offset: SIMD3<Float>, angles: SIMD3<Float>, scale: SIMD3<Float>) {
        self.offset = offset
        self.scale = scale
        let x = simd_quatf(angle: angles.x, axis: SIMD3(1, 0, 0))
        let y = simd_quatf(angle: angles.y, axis: SIMD3(0, 1, 0))
        let z = simd_quatf(angle: angles.z, axis: SIMD3(0, 0, 1))
        rotation = z * y * x
    }

    var matrix: simd_float4x4 {
        var result = simd_float4x4(rotation)
        result[0] *= scale.x
        result[1] *= scale.y
        result[2] *= scale.z
        result[3] = SIMD4(offset, 1)
        return result
    }

    func mixed(with target: Self, weight: Float) -> Self {
        if weight == 1 { return target }
        if weight == 0 { return self }
        var result = self
        result.offset += (target.offset - offset) * weight
        result.rotation = simd_slerp(rotation, target.rotation, weight)
        result.scale += (target.scale - scale) * weight
        return result
    }

    mutating func add(_ target: Self, relativeTo base: Self, weight: Float) {
        offset += (target.offset - base.offset) * weight
        let delta = base.rotation.inverse * target.rotation
        rotation *= simd_slerp(simd_quatf(real: 1, imag: .zero), delta, weight)
        scale += (target.scale - base.scale) * weight
    }
}

struct PuppetClip {
    enum Mode: String { case single, loop, mirror }
    enum BoneTrack { case excluded, held, moving }
    let mode: Mode
    let fps: Double
    let duration: Int
    /// Bone-major TRS samples include the endpoint at frame duration.
    let samples: [PuppetPose]
    let alpha: [Float]
    var tracks: [BoneTrack]
    var markers = [ScriptAnimationMarker]()

    func frame(seconds: Double) throws -> Double {
        let t = seconds * fps
        guard t.isFinite else { throw SceneDrawingError.invalid("puppet playback rate") }
        let end = Double(duration)
        if mode == .single { return t.clamped(to: 0...end) }
        let period = mode == .mirror ? end * 2 : end
        let phase = t.truncatingRemainder(dividingBy: period)
        let adjusted = phase < 0 ? phase + period : phase
        return adjusted > end ? period - adjusted : adjusted
    }

    func sample(bone: Int, frame: Double) -> PuppetPose {
        let i = min(Int(frame), duration - 1)
        let index = bone * (duration + 1) + i
        return samples[index].mixed(with: samples[index + 1], weight: Float(frame - Double(i)))
    }

    func opacity(bone: Int, frame: Double) -> Float {
        let i = min(Int(frame), duration - 1)
        let index = bone * (duration + 1) + i
        return alpha[index] + (alpha[index + 1] - alpha[index]) * Float(frame - Double(i))
    }
}
