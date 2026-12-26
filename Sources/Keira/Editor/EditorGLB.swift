import Foundation
import simd

/// Reader is scoped to the caller's withUnsafeBytes block. Validate each
/// accessor against both the BIN chunk and its view before computing offsets.
struct EditorGLB {
    typealias Rig = EditorModelRig
    let file: EditorMesh.GLTF
    let bytes: UnsafeRawBufferPointer
    private var invalid: EditorFailure { Rig.invalid }

    private struct Access {
        var start: Int
        var stride: Int
        var count: Int
        var width: Int
        var component: Int
        var size: Int
    }

    private func access(_ id: Int, _ type: String, _ formats: [Int], weights: Bool = false) throws -> Access {
        guard file.accessors.indices.contains(id) else { throw invalid }
        let a = file.accessors[id]
        guard a.sparse == nil, a.type == type, formats.contains(a.componentType),
              (a.normalized ?? false) == (weights && a.componentType != 5126),
              (1...(EditorProject.maxTriangles * 3)).contains(a.count),
              file.bufferViews.indices.contains(a.bufferView) else { throw invalid }
        let componentSize = a.componentType == 5121 ? 1 : a.componentType == 5123 ? 2 : 4
        let width = type == "SCALAR" ? 1 : type == "VEC3" ? 3 : type == "VEC4" ? 4 : 16
        let size = width * componentSize
        let v = file.bufferViews[a.bufferView]
        let offset = v.byteOffset ?? 0, shift = a.byteOffset ?? 0, stride = v.byteStride ?? size
        guard v.buffer == 0, (0...bytes.count).contains(offset), v.byteLength >= size,
              v.byteLength <= bytes.count - offset, (0...v.byteLength).contains(shift),
              (size...252).contains(stride), (a.count - 1)*stride + size <= v.byteLength - shift else { throw invalid }
        return Access(start: offset + shift, stride: stride, count: a.count, width: width,
                      component: a.componentType, size: componentSize)
    }

    private func integer(_ a: Access, _ i: Int, _ k: Int = 0) -> Int {
        let offset = a.start + i*a.stride + k*a.size
        switch a.size {
        case 1: return Int(bytes[offset])
        case 2: return Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        default: return Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }

    private func number(_ a: Access, _ i: Int, _ k: Int) -> Float {
        if a.component == 5126 { return Float(bitPattern: UInt32(integer(a,i,k))) }
        return Float(integer(a,i,k)) / (a.size == 1 ? 255 : 65535)
    }

    private func floats(_ a: Access) -> [Float] {
        var data = [Float]()
        data.reserveCapacity(a.count * a.width)
        for i in 0..<a.count { for k in 0..<a.width { data.append(number(a,i,k)) } }
        return data
    }

    private func clips(_ mapping: [Int]) throws -> [Rig.Clip] {
        let animations = file.animations ?? []
        guard animations.count <= 64 else { throw invalid }
        var total = 0
        return try animations.enumerated().map { index, animation in
            guard (1...1536).contains(animation.channels.count) else { throw invalid }
            let tracks = try animation.channels.map { channel -> Rig.Track in
                let target = channel.target
                guard mapping.indices.contains(target.node), animation.samplers.indices.contains(channel.sampler),
                      let path = Rig.Track.Path(rawValue: target.path) else { throw invalid }
                let sampler = animation.samplers[channel.sampler]
                guard let curve = Rig.Track.Interpolation(rawValue: sampler.interpolation ?? "LINEAR") else { throw invalid }
                let input = try access(sampler.input, "SCALAR", [5126])
                let output = try access(sampler.output, path == .rotation ? "VEC4" : "VEC3", [5126])
                total += input.count
                guard total <= Rig.maxKeys, output.count == input.count * (curve == .cubic ? 3 : 1) else { throw invalid }
                return Rig.Track(node: mapping[target.node], path: path, interpolation: curve,
                                 times: floats(input), values: floats(output))
            }
            let name = animation.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Rig.Clip(name: name.isEmpty ? "Animation \(index + 1)" : name,
                            duration: tracks.compactMap { $0.times.last }.max() ?? 0, tracks: tracks)
        }
    }

    /// Store parents first. A node can have one parent and cannot be part
    /// of a loop, including in a disconnected skeleton.
    private func hierarchy(_ nodes: [EditorMesh.GLTF.Node]) throws -> (order: [Int], rig: [Rig.Node], active: Set<Int>) {
        guard (1...Rig.maxNodes).contains(nodes.count) else { throw invalid }
        var parent = [Int](repeating: -1, count: nodes.count)
        for (i,node) in nodes.enumerated() {
            for child in node.children ?? [] {
                guard nodes.indices.contains(child), parent[child] == -1 else { throw invalid }
                parent[child] = i
            }
        }
        var order = parent.indices.filter { parent[$0] == -1 }
        var active = Set(order)
        if let scenes = file.scenes {
            let selected = file.scene ?? 0
            guard scenes.indices.contains(selected) else { throw invalid }
            active = Set(scenes[selected].nodes ?? [])
            guard active.isSubset(of: order) else { throw invalid }
        }
        var rig = [Rig.Node]()
        var i = 0
        while i < order.count {
            let original = order[i], node = nodes[original]
            let children = node.children ?? []
            order.append(contentsOf: children)
            if active.contains(original) { active.formUnion(children) }
            guard node.matrix == nil || (node.rotation == nil && node.translation == nil && node.scale == nil) else { throw invalid }
            rig.append(.init(parent: order.firstIndex(of: parent[original]) ?? -1,
                             translation: node.translation ?? [0,0,0], rotation: node.rotation ?? [0,0,0,1],
                             scale: node.scale ?? [1,1,1], matrix: node.matrix))
            i += 1
        }
        guard order.count == nodes.count else { throw invalid }
        return (order,rig,active)
    }

    private struct Output {
        var points = [SIMD3<Float>]()
        var influences = [UInt16]()
        var bones = [Rig.Bone]()
        var palette = [simd_float4x4]()
        var local = Bounds()
        var world = Bounds()
    }

    private struct Bounds {
        var low = SIMD3<Float>(repeating: .infinity)
        var high = SIMD3<Float>(repeating: -.infinity)
        mutating func add(_ point: SIMD3<Float>) throws {
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite, abs(point).max() <= 1e12 else { throw Rig.invalid }
            low = simd_min(low,point)
            high = simd_max(high,point)
        }
        var frame: [Float] {
            let center = (high + low) * 0.5
            return [center.x, center.y, center.z, simd_length(high - low) * 0.5]
        }
    }

    func load() throws -> EditorAsset {
        guard (1...Rig.maxNodes).contains(file.meshes.count) else { throw invalid }
        let nodes = file.nodes ?? file.meshes.indices.map { EditorMesh.GLTF.Node(mesh: $0) }
        let (order, rigNodes, active) = try hierarchy(nodes)
        let world = try Rig.worldTransforms(rigNodes)
        var mapping = [Int](repeating: 0, count: order.count)
        for (i,node) in order.enumerated() { mapping[node] = i }
        var result = Output()
        var skins = [Int: Int]()
        for i in nodes.indices where active.contains(i) {
            let node = nodes[i]
            guard let mesh = node.mesh else { continue }
            guard file.meshes.indices.contains(mesh) else { throw invalid }
            let base: Int, count: Int
            if let skin = node.skin {
                guard let list = file.skins, list.indices.contains(skin) else { throw invalid }
                let item = list[skin]
                count = item.joints.count
                if let existing = skins[skin] {
                    base = existing
                } else {
                    base = result.bones.count
                    guard count > 0, base + count <= Rig.maxBones else { throw invalid }
                    let matrices = try item.inverseBindMatrices.map { try access($0,"MAT4",[5126]) }
                    guard matrices == nil || matrices?.count == count else { throw invalid }
                    for (k,joint) in item.joints.enumerated() {
                        guard mapping.indices.contains(joint) else { throw invalid }
                        let inverse = matrices.map { a in (0..<16).map { number(a,k,$0) } } ?? Self.identity
                        let bone = mapping[joint]
                        result.bones.append(.init(node: bone, inverse: inverse))
                        result.palette.append(world[bone] * (try Rig.transform(inverse)))
                    }
                    skins[skin] = base
                }
            } else {
                base = result.bones.count
                count = 1
                guard base < Rig.maxBones else { throw invalid }
                result.bones.append(.init(node: mapping[i], inverse: Self.identity))
                result.palette.append(world[mapping[i]])
            }
            for primitive in file.meshes[mesh].primitives {
                try append(primitive, skinned: node.skin != nil, base: base, count: count, to: &result)
            }
        }
        var influences = Data()
        let bytes = try result.influences.withUnsafeBytes { raw in
            try EditorMesh.packed(result.points) { first in
                if file.nodes != nil {
                    influences.append(contentsOf: raw[(first * 16)..<((first + 3) * 16)])
                }
            }
        }
        guard file.nodes != nil else {
            guard (file.animations ?? []).isEmpty, (file.skins ?? []).isEmpty else { throw invalid }
            return EditorAsset(kind: .model, bytes: bytes)
        }
        let rig = Rig(nodes: rigNodes, bones: result.bones, clips: try clips(mapping),
                      influences: influences,
                      localFrame: result.local.frame, worldFrame: result.world.frame)
        try rig.validate(vertices: bytes.count / 24)
        return EditorAsset(kind: .model, bytes: bytes, rig: rig)
    }

    private static let identity: [Float] = [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]

    private func append(_ p: EditorMesh.GLTF.Mesh.Primitive, skinned: Bool, base: Int, count: Int,
                        to output: inout Output) throws {
        guard (p.mode ?? 4) == 4, let position = p.attributes["POSITION"] else { throw invalid }
        let verts = try access(position, "VEC3", [5126])
        let indices = try p.indices.map { try access($0,"SCALAR",[5121,5123,5125]) }
        let n = indices?.count ?? verts.count
        guard n.isMultiple(of: 3), output.points.count + n <= EditorProject.maxTriangles * 3 else { throw invalid }
        var joints: Access?, weights: Access?
        if skinned {
            guard let j = p.attributes["JOINTS_0"], let w = p.attributes["WEIGHTS_0"],
                  p.attributes["WEIGHTS_1"] == nil, p.attributes["JOINTS_1"] == nil else { throw invalid }
            joints = try access(j,"VEC4",[5121,5123])
            weights = try access(w,"VEC4",[5121,5123,5126],weights: true)
            guard joints?.count == verts.count, weights?.count == verts.count else { throw invalid }
        }
        for index in 0..<n {
            let v = indices.map { integer($0,index) } ?? index
            guard v < verts.count else { throw invalid }
            let point = SIMD3<Float>(number(verts,v,0),number(verts,v,1),number(verts,v,2))
            try output.local.add(point)
            output.points.append(point)
            var ids = SIMD4<UInt16>(repeating: UInt16(base))
            var mix = SIMD4<Float>(1,0,0,0)
            if let joints, let weights {
                for k in 0..<4 {
                    let id = integer(joints,v,k)
                    guard id < count else { throw invalid }
                    ids[k] = UInt16(base + id)
                    mix[k] = number(weights,v,k)
                    guard (0...1).contains(mix[k]) else { throw invalid }
                }
                guard mix.sum() > 1e-6 else { throw invalid }
                mix /= mix.sum()
            }
            var world = SIMD4<Float>.zero
            for k in 0..<4 {
                output.influences.append(ids[k])
                if mix[k] > 0 { world += (output.palette[Int(ids[k])] * SIMD4(point,1)) * mix[k] }
            }
            for k in 0..<4 { output.influences.append(UInt16(clamping: Int((65535 * mix[k]).rounded()))) }
            try output.world.add(SIMD3(world.x,world.y,world.z))
        }
    }
}
