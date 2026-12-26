// SPDX-License-Identifier: MIT

import Foundation
import simd

/// All offsets are absolute from MDLV. Extension bodies are confined to their
/// own ranges. No string in a model can initiate an I/O or script operation.
struct PuppetModel {
    let mesh: SceneMesh
    struct Surface {
        let variants: [String]
        let range: Range<Int>
    }
    let surfaces: [Surface]
    let secondUV: Bool
    let vertices: [PuppetVertex]
    let indices: [UInt16]
    let bones: [PuppetBone]
    struct Attachment {
        let bone: Int
        let local: simd_float4x4
    }
    let attachments: [String: Attachment]
    let clips: [Int: PuppetClip]

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 32 * 1_048_576 else { throw SceneDrawingError.budget("puppet bytes") }
        return try data.withUnsafeBytes { bytes in
            var reader = PuppetReader(bytes: bytes, end: bytes.count)
            return try reader.readModel()
        }
    }
}

private struct PuppetReader {
    let bytes: UnsafeRawBufferPointer
    var end: Int
    var cursor = 0
    var remaining: Int { end - cursor }

    mutating func take(_ count: Int) throws -> Int {
        guard count >= 0, count <= remaining else { throw SceneDrawingError.invalid("truncated puppet") }
        defer { cursor += count }
        return cursor
    }

    mutating func byte() throws -> UInt8 { bytes[try take(1)] }

    mutating func index() throws -> UInt16 {
        let offset = try take(2)
        return UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
    }

    mutating func word() throws -> Int {
        let offset = try take(4)
        return Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }

    mutating func scalar() throws -> Float {
        let value = Float(bitPattern: UInt32(try word()))
        guard abs(value) <= 1_000_000 else { throw SceneDrawingError.invalid("puppet attribute") }
        return value
    }

    mutating func vector() throws -> SIMD3<Float> { try SIMD3(scalar(), scalar(), scalar()) }
    mutating func column() throws -> SIMD4<Float> { try SIMD4(vector(), scalar()) }

    mutating func string(limit: Int = 1_024) throws -> String {
        let start = cursor
        while cursor < end, cursor - start <= limit {
            if try byte() == 0 {
                guard let value = String(bytes: bytes[start..<(cursor - 1)], encoding: .utf8) else {
                    throw SceneDrawingError.invalid("puppet text")
                }
                return value
            }
        }
        throw SceneDrawingError.invalid("puppet string length")
    }

    mutating func section() throws -> Self {
        let stop = try word()
        guard stop >= cursor, stop <= end else { throw SceneDrawingError.invalid("puppet section offset") }
        defer { cursor = stop }
        return Self(bytes: bytes, end: stop, cursor: cursor)
    }

    mutating func readModel() throws -> PuppetModel {
        let signature = try string(limit: 8)
        let versions = ["MDLV0004": 4, "MDLV0013": 13, "MDLV0014": 14, "MDLV0016": 16,
                        "MDLV0017": 17, "MDLV0019": 19, "MDLV0021": 21, "MDLV0023": 23, "MDLV0026": 26]
        guard let version = versions[signature] else { throw SceneDrawingError.unsupported("MDLV version") }
        let format = try word()
        let skinCount = try word()
        let surfaceCount = try word()
        guard (1...8).contains(skinCount), (1...16).contains(surfaceCount), skinCount * surfaceCount <= 32 else {
            throw SceneDrawingError.budget("MDLV skins or surfaces")
        }
        let skinned = (format & 0x01800000) != 0
        guard !skinned || surfaceCount == 1 else {
            throw SceneDrawingError.unsupported("multiple rigged MDLV surfaces")
        }

        // Indices restart at zero for each surface. Expand them into one
        // bounded triangle buffer, with one material range per draw.
        var surfaces = [PuppetModel.Surface]()
        var combined = [MeshVertex]()
        var vertices = [PuppetVertex]()
        var indices = [UInt16]()
        var channels = 0
        var indexCount = 0
        var inputCount = 0
        for _ in 0..<surfaceCount {
            var names = [String]()
            for _ in 0..<skinCount { names.append(try readMaterial()) }
            let part = try readGeometry(version: version, format: format, indexLimit: SceneMesh.vertexLimit - combined.count)
            inputCount += part.vertices.count
            guard inputCount <= SceneMesh.vertexLimit else { throw SceneDrawingError.budget("MDLV surface vertices") }
            let first = combined.count
            for index in part.indices { combined.append(part.vertices[Int(index)].vertex) }
            surfaces.append(PuppetModel.Surface(variants: names, range: first..<combined.count))
            if skinned {
                vertices = part.vertices
                indices = part.indices
                channels = part.channels
                indexCount = part.indexCount
            } else if version >= 23 {
                guard try byte() == 0, try byte() == 0, try word() == 0 else {
                    throw SceneDrawingError.unsupported("MDLV surface extension")
                }
            }
        }
        let mesh = try SceneMesh(vertices: combined)
        guard mesh.vertices.count == combined.count else { throw SceneDrawingError.invalid("MDLV topology") }
        var bones: [PuppetBone] = []
        var attachments: [String: PuppetModel.Attachment] = [:]
        var clips: [Int: PuppetClip] = [:]
        if skinned {
            let ranges = try readRanges(version: version, vertices: vertices.count, indexCount: indexCount)
            let skeleton = try string(limit: 8)
            guard ["MDLS0001", "MDLS0002", "MDLS0003", "MDLS0004"].contains(skeleton) else {
                throw SceneDrawingError.unsupported("MDLS version")
            }
            var record = try section()
            bones = try record.readBones()
            guard ranges == nil || ranges?.count == bones.count,
                  vertices.allSatisfy({ Int(simd_reduce_max($0.joints)) < bones.count }) else {
                throw SceneDrawingError.invalid("puppet skin references")
            }
            var influential = ranges?.active ?? []
            if channels == 8 {
                for vertex in vertices {
                    for j in 0..<4 where vertex.weights[j] > 0 { influential.insert(Int(vertex.joints[j])) }
                }
                // A joint with no direct weights can still move a child.
                for i in bones.indices.reversed() where influential.contains(i) && bones[i].parent >= 0 {
                    influential.insert(bones[i].parent)
                }
            }
            // Each optional block is permitted once in its authored order.
            var last = 0
            while remaining > 0 && bytes[cursor] != 0 {
                let tag = try string(limit: 8)
                var body = try section()
                switch tag {
                case "MDAT0001" where last == 0:
                    attachments = try body.readAttachments(bones: bones.count)
                    for attachment in attachments.values {
                        var i = attachment.bone
                        while i >= 0 && influential.insert(i).inserted { i = bones[i].parent }
                    }
                    last = 1
                case "MDLA0001", "MDLA0002", "MDLA0003", "MDLA0004", "MDLA0005", "MDLA0006":
                    guard last < 2 else { throw SceneDrawingError.invalid("MDLA order") }
                    clips = try body.readClips(version: tag, bones: bones.count, channels: channels, influential: influential)
                    last = 2
                case "MDLE0002" where last < 3:
                    guard try body.word() == bones.count * 64, body.remaining == bones.count * 64 else {
                        throw SceneDrawingError.invalid("MDLE matrix block")
                    }
                    last = 3
                default: throw SceneDrawingError.unsupported("MDLV extension")
                }
            }
        }
        guard bytes[cursor..<end].allSatisfy({ $0 == 0 }) else {
            throw SceneDrawingError.unsupported("MDLV trailing data")
        }
        return PuppetModel(mesh: mesh, surfaces: surfaces, secondUV: format == 39, vertices: vertices, indices: indices,
                           bones: bones, attachments: attachments, clips: clips)
    }

    private mutating func readMaterial() throws -> String {
        let material = try string()
        let path = material.lowercased()
        guard path.hasPrefix("materials/"), path.hasSuffix(".json"), !path.contains("\\"),
              !path.contains(":"), path.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw SceneDrawingError.invalid("MDLV material path")
        }
        return material
    }

    private mutating func readGeometry(version: Int, format: Int, indexLimit: Int) throws
        -> (vertices: [PuppetVertex], indices: [UInt16], indexCount: Int, channels: Int) {
        let channels = try word()
        guard channels == 0 || (format == 0x01800009 &&
                ((version == 16 && channels == 4) || (version == 23 && channels == 8))) else {
            throw SceneDrawingError.unsupported("extra MDLV vertex channels")
        }
        if version >= 17 {
            _ = try vector()
            _ = try vector()
        }
        let layout = try version >= 16 ? word() : format
        let skinned = (layout & 0x01800000) != 0
        let width: Int
        switch layout {
        case 9: width = 20
        case 11: width = 32
        case 15: width = 48
        case 39: width = 56
        case 0x01800009: width = 52
        case 0x0180000f: width = 80
        default: throw SceneDrawingError.unsupported("MDLV vertex layout")
        }
        guard format == layout || (format == 0x01800009 && layout == 0x0180000f) else {
            throw SceneDrawingError.invalid("MDLV vertex flags")
        }
        let byteCount = try word()
        guard byteCount.isMultiple(of: width), byteCount <= remaining,
              (3...65_536).contains(byteCount / width) else { throw SceneDrawingError.invalid("MDLV vertex count") }
        var vertices: [PuppetVertex] = []
        vertices.reserveCapacity(byteCount / width)
        for _ in 0..<(byteCount / width) {
            let point = try vector()
            let normal = try layout & 2 == 0 ? SIMD3<Float>(0, 0, 1) : vector()
            if layout & 4 != 0 { _ = try column() } // tangent and handedness
            var joints = SIMD4<UInt16>.zero
            var weights = SIMD4<Float>(1, 0, 0, 0)
            if skinned {
                for j in 0..<4 {
                    guard let joint = UInt16(exactly: try word()) else {
                        throw SceneDrawingError.invalid("puppet joint")
                    }
                    joints[j] = joint
                }
                weights = try column()
                let sum = simd_reduce_add(weights)
                guard simd_reduce_min(weights) >= 0, abs(sum - 1) <= 0.002 else {
                    throw SceneDrawingError.invalid("puppet weights")
                }
                weights /= sum
            }
            let uv = try SIMD2(scalar(), 1 - scalar())
            var vertex = MeshVertex(point, simd_length_squared(normal) > 1e-16 ? normal : SIMD3(0, 0, 1), uv)
            if layout == 39 {
                vertex.uv.z = try scalar()
                vertex.uv.w = try 1 - scalar()
            }
            vertices.append(PuppetVertex(vertex: vertex, joints: joints, weights: weights))
        }

        let indexBytes = try word()
        guard indexBytes > 0, indexBytes.isMultiple(of: 6), indexBytes <= remaining,
              indexBytes <= 2 * indexLimit else { throw SceneDrawingError.invalid("MDLV index count") }
        var indices: [UInt16] = []
        indices.reserveCapacity(indexBytes / 2)
        for _ in 0..<(indexBytes / 6) {
            let a = try index(), b = try index(), c = try index()
            guard Int(max(a, b, c)) < vertices.count else { throw SceneDrawingError.invalid("MDLV triangle") }
            let start = vertices[Int(a)].vertex.point
            let first = vertices[Int(b)].vertex.point - start
            let second = vertices[Int(c)].vertex.point - start
            // Keep animated topology in lockstep with SceneMesh's face filter.
            guard simd_length_squared(simd_cross(first, second)) > 1e-20 else { continue }
            indices.append(a)
            indices.append(b)
            indices.append(c)
        }
        guard !indices.isEmpty else { throw SceneDrawingError.invalid("empty MDLV surface") }
        return (vertices, indices, indexBytes / 2, channels)
    }

    private mutating func readRanges(version: Int, vertices: Int, indexCount: Int) throws
        -> (count: Int, active: Set<Int>)? {
        guard version >= 21 else { return nil }
        switch try byte() {
        case 0: break
        case 1:
            guard try word() == 1, try word() == vertices * 12 else {
                throw SceneDrawingError.unsupported("MDLV alternate positions")
            }
            _ = try take(vertices * 12)
        default: throw SceneDrawingError.unsupported("MDLV geometry flags")
        }
        let flag = try byte()
        let size = try word()
        guard flag == 1, size.isMultiple(of: 16), size <= 512 * 16 else {
            throw SceneDrawingError.invalid("puppet draw ranges")
        }
        var active = Set<Int>()
        var singleSurface = false
        for _ in 0..<(size / 16) {
            let bone = try word(), flags = try word(), start = try word(), count = try word()
            guard bone < size / 16, flags == 0, start + count <= indexCount, count.isMultiple(of: 3) else {
                throw SceneDrawingError.invalid("puppet draw range")
            }
            if count > 0 { active.insert(bone) }
            // A single root range spanning the entire index buffer describes
            // the surface, not a per-bone table. Joint validation still uses
            // the actual skeleton, including bones with no separate draw.
            singleSurface = version == 23 && size == 16 && start == 0 && count == indexCount
        }
        if version >= 23, try word() != 0 { throw SceneDrawingError.unsupported("MDLV submeshes") }
        return singleSurface ? nil : (size / 16, active)
    }

    private mutating func readAttachments(bones: Int) throws -> [String: PuppetModel.Attachment] {
        let count = Int(try index())
        guard count <= 512 else { throw SceneDrawingError.budget("puppet attachments") }
        var result: [String: PuppetModel.Attachment] = [:]
        for _ in 0..<count {
            let bone = Int(try index()), name = try string()
            let local = try simd_float4x4(columns: (column(), column(), column(), column()))
            guard bone < bones, !name.isEmpty, result[name] == nil,
                  local[0].w == 0, local[1].w == 0, local[2].w == 0, local[3].w == 1 else {
                throw SceneDrawingError.invalid("puppet attachment")
            }
            result[name] = PuppetModel.Attachment(bone: bone, local: local)
        }
        guard remaining == 0 else { throw SceneDrawingError.invalid("puppet attachment size") }
        return result
    }

    private mutating func readBones() throws -> [PuppetBone] {
        let count = try word()
        guard (1...512).contains(count) else { throw SceneDrawingError.budget("puppet bone count") }
        var global: [simd_float4x4] = []
        var result: [PuppetBone] = []
        for i in 0..<count {
            let name = try string()
            let flags = try word()
            let parent = Int(Int32(bitPattern: UInt32(try word())))
            guard flags <= 1, parent >= -1, parent < i, try word() == 64 else {
                throw SceneDrawingError.invalid("puppet bone hierarchy")
            }
            let local = try simd_float4x4(columns: (column(), column(), column(), column()))
            _ = try string(limit: 16_384) // optional editor metadata
            let rest = try PuppetPose(matrix: local)
            let matrix = parent == -1 ? local : global[parent] * local
            let inverse = simd_inverse(matrix)
            guard matrix.puppetIsBounded, inverse.puppetIsBounded else {
                throw SceneDrawingError.invalid("puppet bind transform")
            }
            global.append(matrix)
            result.append(PuppetBone(parent: parent, rest: rest, inverseBind: inverse, name: name))
        }
        // Later MDLS revisions carry additional editor and constraint data.
        // Only the serialized bind transforms and baked MDLA samples are used.
        return result
    }

    private mutating func readClips(version: String, bones: Int, channels: Int, influential: Set<Int>) throws
        -> [Int: PuppetClip] {
        let count = try word()
        guard (1...128).contains(count) else { throw SceneDrawingError.budget("puppet clips") }
        var samplesLeft = 524_288
        var results: [Int: PuppetClip] = [:]
        for _ in 0..<count {
            let id = try word()
            guard results[id] == nil, try word() == 0 else {
                throw SceneDrawingError.invalid("puppet clip identifier")
            }
            _ = try string()
            let modeName = try string(limit: 16)
            guard let mode = PuppetClip.Mode(rawValue: modeName) else {
                throw SceneDrawingError.unsupported("puppet playback mode")
            }
            let fps = try scalar()
            let duration = try word()
            guard fps > 0, fps <= 1_000, (1...65_535).contains(duration),
                  try word() == 0, try word() == bones else {
                throw SceneDrawingError.invalid("puppet clip timing or bone count")
            }
            let samples = (duration + 1) * bones
            guard samples <= samplesLeft, samples * 36 <= remaining else {
                throw SceneDrawingError.budget("puppet frame samples")
            }
            samplesLeft -= samples
            var poses: [PuppetPose] = []
            poses.reserveCapacity(samples)
            var tracks = [PuppetClip.BoneTrack]()
            tracks.reserveCapacity(bones)
            for _ in 0..<bones {
                let disabled = try word()
                guard disabled <= 1, try word() == (duration + 1) * 36 else {
                    throw SceneDrawingError.invalid("puppet bone samples")
                }
                // Even excluded bones carry a complete block of baked poses.
                // Validate every sample without treating it as a keyed limb.
                let first = poses.count
                for _ in 0...duration {
                    poses.append(try PuppetPose(offset: vector(), angles: vector(), scale: vector()))
                }
                let held = poses[(first + 1)...].allSatisfy { $0 == poses[first] }
                tracks.append(disabled == 1 ? .excluded : held ? .held : .moving)
            }
            // Retain only bounded timing and names. Nothing in the label
            // can supply executable code or select a host callback.
            let labels = try word()
            guard labels <= 256 else { throw SceneDrawingError.budget("puppet clip labels") }
            var markers = [ScriptAnimationMarker]()
            for _ in 0..<labels {
                let frame = try scalar()
                let label = try string(limit: 4_096)
                if let marker = ScriptAnimationMarker(frame: Double(frame), label: label, duration: duration) {
                    markers.append(marker)
                }
            }
            let extra: Int
            switch version {
            case "MDLA0001", "MDLA0002": extra = 0
            case "MDLA0003": extra = 5
            case "MDLA0004": extra = 6
            case "MDLA0005": extra = 30
            default: extra = 31
            }
            let offset = try take(extra)
            var alpha = [Float]()
            if channels != 0 {
                let expected = channels == 4 ? "MDLA0003" : "MDLA0006"
                guard version == expected, bytes[cursor - 5] == 1,
                      bytes[offset..<(cursor - 5)].allSatisfy({ $0 == 0 }),
                      bytes[(cursor - 4)..<cursor].allSatisfy({ $0 == 0 }) else {
                    throw SceneDrawingError.unsupported("puppet auxiliary animation layout")
                }
                if channels == 4 { alpha.reserveCapacity(samples) }
                for bone in 0..<bones {
                    guard try word() == (duration + 1) * 4 else {
                        throw SceneDrawingError.invalid("puppet scalar samples")
                    }
                    for _ in 0...duration {
                        let value = try scalar()
                        if channels == 4 {
                            guard (-0.001...1.001).contains(value) else {
                                throw SceneDrawingError.invalid("puppet opacity")
                            }
                            alpha.append(min(1, max(0, value)))
                        } else if value != 0 && influential.contains(bone) {
                            // Semantics of this channel are unknown. Only inert
                            // values or completely unused joints are admissible.
                            throw SceneDrawingError.unsupported("active auxiliary puppet channel")
                        }
                    }
                    guard try word() == 0 else { throw SceneDrawingError.unsupported("puppet scalar track flags") }
                }
            } else if !bytes[offset..<cursor].allSatisfy({ $0 == 0 }) {
                throw SceneDrawingError.unsupported("puppet auxiliary animation channels")
            }
            results[id] = PuppetClip(mode: mode, fps: Double(fps), duration: duration, samples: poses,
                                     alpha: alpha, tracks: tracks, markers: markers)
        }
        guard remaining == 0 else { throw SceneDrawingError.invalid("MDLA size") }
        return results
    }
}
