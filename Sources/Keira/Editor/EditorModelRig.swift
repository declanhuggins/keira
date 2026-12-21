import Foundation
import simd

struct EditorModelMotion: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable { case loop, once, alternate }
    var clip = 0
    var rate = 1.0
    var offset = 0.0
    var mode = Mode.loop

    var valid: Bool { (-1..<64).contains(clip) && (-4...4).contains(rate) && (0...1).contains(offset) }
}

extension EditorLayer {
    var motionSettings: EditorModelMotion {
        get { modelMotion ?? .init() }
        set { modelMotion = newValue }
    }
}

/// Validated local TRS tracks and a skin palette. No GLB document, resource
/// references or author JavaScript reach the WebGL player.
struct EditorModelRig: Codable, Equatable, Sendable {
    static let invalid = EditorFailure("Invalid or unsupported GLB rig. Use embedded triangle geometry, up to four skin influences per vertex and node transform animation.")
    static let maxNodes = 512
    static let maxBones = 512
    static let maxKeys = 131_072

    struct Node: Codable, Equatable, Sendable {
        var parent: Int
        var translation: [Float]
        var rotation: [Float]
        var scale: [Float]
        var matrix: [Float]?

        func local() throws -> simd_float4x4 {
            guard valid(translation, 3), valid(rotation, 4), valid(scale, 3) else { throw invalid }
            if let matrix { return try EditorModelRig.transform(matrix) }
            let q = simd_quatf(vector: SIMD4<Float>(rotation))
            guard (0.99...1.01).contains(q.length) else { throw invalid }
            var m = simd_float4x4(q.normalized)
            for i in 0..<3 { m[i] *= scale[i] }
            m[3] = SIMD4(SIMD3<Float>(translation), 1)
            return m
        }
    }

    struct Bone: Codable, Equatable, Sendable {
        var node: Int
        var inverse: [Float]
    }

    struct Track: Codable, Equatable, Sendable {
        enum Path: String, Codable, Sendable { case translation, rotation, scale }
        enum Interpolation: String, Codable, Sendable {
            case linear = "LINEAR", step = "STEP", cubic = "CUBICSPLINE"
        }
        var node: Int
        var path: Path
        var interpolation: Interpolation
        var times: [Float]
        var values: [Float]

        func validate() throws {
            let n = path == .rotation ? 4 : 3
            let stride = interpolation == .cubic ? 3 : 1
            guard !times.isEmpty, times.count <= maxKeys, times.allSatisfy({ (0...86_400).contains($0) }),
                  zip(times,times.dropFirst()).allSatisfy({ $0 < $1 }),
                  valid(values, times.count * n * stride) else { throw invalid }
            if path == .rotation {
                for i in times.indices {
                    let k = (i * stride + stride / 2) * 4
                    let q = SIMD4(values[k], values[k+1], values[k+2], values[k+3])
                    guard (0.99...1.01).contains(simd_length(q)) else { throw invalid }
                }
            }
        }
    }

    struct Clip: Codable, Equatable, Sendable {
        let name: String
        let duration: Float
        let tracks: [Track]
    }

    var nodes: [Node]
    var bones: [Bone]
    var clips: [Clip]
    /// Four UInt16 indices followed by four normalized UInt16 weights per vertex.
    var influences: Data
    /// xyz center and radius, before and after applying the bind pose.
    var localFrame: [Float]
    var worldFrame: [Float]

    private static func valid(_ values: [Float], _ count: Int) -> Bool {
        values.count == count && values.allSatisfy { $0.isFinite && abs($0) <= 1e12 }
    }

    static func transform(_ matrix: [Float]) throws -> simd_float4x4 {
        guard valid(matrix,16), matrix[3] == 0, matrix[7] == 0, matrix[11] == 0, matrix[15] == 1 else { throw invalid }
        return matrix.withUnsafeBytes { $0.loadUnaligned(as: simd_float4x4.self) }
    }

    static func worldTransforms(_ nodes: [Node]) throws -> [simd_float4x4] {
        guard (1...maxNodes).contains(nodes.count) else { throw invalid }
        var result = [simd_float4x4]()
        for node in nodes {
            guard node.parent == -1 || result.indices.contains(node.parent) else { throw invalid }
            let local = try node.local()
            let m = node.parent == -1 ? local : result[node.parent] * local
            guard (0..<4).allSatisfy({ abs(m[$0]).max() <= 1e12 }) else { throw invalid }
            result.append(m)
        }
        return result
    }

    func validate(vertices: Int) throws {
        _ = try Self.worldTransforms(nodes)
        guard (1...Self.maxBones).contains(bones.count), clips.count <= 64,
              influences.count == vertices * 16, Self.valid(localFrame, 4), Self.valid(worldFrame, 4),
              localFrame[3] > 1e-12, worldFrame[3] > 1e-12 else { throw Self.invalid }
        for bone in bones {
            guard nodes.indices.contains(bone.node) else { throw Self.invalid }
            _ = try Self.transform(bone.inverse)
        }
        try influences.withUnsafeBytes { raw in
            for i in stride(from: 0, to: raw.count, by: 16) {
                var sum = 0
                for j in 0..<4 {
                    let slot = i + j*2
                    let bone = Int(raw.loadUnaligned(fromByteOffset: slot, as: UInt16.self))
                    guard bones.indices.contains(bone) else { throw Self.invalid }
                    sum += Int(raw.loadUnaligned(fromByteOffset: slot + 8, as: UInt16.self))
                }
                guard (65532...65538).contains(sum) else { throw Self.invalid }
            }
        }
        var total = 0
        for clip in clips {
            guard clip.name.utf8.count <= 256, (1...1536).contains(clip.tracks.count) else { throw Self.invalid }
            var seen = Set<String>()
            for track in clip.tracks {
                total += track.times.count
                guard total <= Self.maxKeys, nodes.indices.contains(track.node), nodes[track.node].matrix == nil,
                      seen.insert("\(track.node)-\(track.path.rawValue)").inserted else { throw Self.invalid }
                try track.validate()
            }
            guard clip.duration == clip.tracks.compactMap({ $0.times.last }).max() else { throw Self.invalid }
        }
    }
}
