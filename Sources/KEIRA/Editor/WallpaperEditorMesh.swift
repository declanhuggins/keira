import Foundation
import simd

/// Geometry imports never resolve linked material files, external buffers,
/// scripts or textures. The player receives vertices and optional animation data.
enum EditorMesh {
    static let triangleBytes = 3 * 6 * MemoryLayout<Float>.stride
    private static let invalid = EditorFailure("Use an OBJ, static binary FBX or binary glTF 2.0 model with valid triangulatable faces and embedded positions.")
    private static let limit = EditorProject.maxTriangles * 3

    static func validate(_ data: Data) throws {
        guard !data.isEmpty, data.count % triangleBytes == 0,
              data.count / triangleBytes <= EditorProject.maxTriangles else { throw invalid }
        try data.withUnsafeBytes { bytes in
            for offset in stride(from: 0, to: bytes.count, by: 4) {
                let value = Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                guard value.isFinite, abs(value) < 2 else { throw invalid }
            }
        }
    }

    /// Report the first source vertex of each emitted triangle so callers can
    /// discard matching per-vertex attributes when a face has no valid normal.
    static func packed(_ vertices: [SIMD3<Float>], keepingTriangle: (Int) -> Void = { _ in }) throws -> Data {
        guard var low = vertices.first, vertices.count.isMultiple(of: 3) else { throw invalid }
        var high = low
        for point in vertices {
            guard point.x.isFinite && point.y.isFinite && point.z.isFinite,
                  abs(point).max() <= 1e12 else { throw invalid }
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
        let center = (high + low) * 0.5
        let radius = simd_length(high - low) * 0.5
        guard radius > 1e-12 else { throw invalid }
        var values: [Float] = []
        values.reserveCapacity(vertices.count * 6)
        for i in stride(from: 0, to: vertices.count, by: 3) {
            let points = vertices[i...i+2].map { ($0 - center) / radius }
            let normal = simd_normalize(simd_cross(points[1] - points[0], points[2] - points[0]))
            guard normal.x.isFinite && normal.y.isFinite && normal.z.isFinite else { continue }
            keepingTriangle(i)
            for p in points {
                values.append(contentsOf: [p.x, p.y, p.z, normal.x, normal.y, normal.z])
            }
        }
        let data = values.withUnsafeBytes { Data($0) }
        try validate(data)
        return data
    }

    static func obj(_ data: Data) throws -> Data {
        guard let text = String(data: data, encoding: .utf8) else { throw invalid }
        var points: [SIMD3<Float>] = [], triangles: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.utf8.count < 65_536 else { throw invalid }
            let words = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
            switch words.first {
            case "v":
                guard words.count >= 4, points.count < limit,
                      let x = Float(words[1]), let y = Float(words[2]), let z = Float(words[3]) else { throw invalid }
                points.append([x, y, z])
            case "f":
                guard (4...4097).contains(words.count), triangles.count + 3 * (words.count - 3) <= limit else { throw invalid }
                let face = try words.dropFirst().map { word in
                    guard let raw = Int(word.prefix { $0 != "/" }), raw != 0 else { throw invalid }
                    let index = raw > 0 ? raw - 1 : points.count + raw
                    guard points.indices.contains(index) else { throw invalid }
                    return points[index]
                }
                for i in 2..<face.count { triangles.append(contentsOf: [face[0], face[i-1], face[i]]) }
            default: break
            }
        }
        return try packed(triangles)
    }

    struct GLTF: Decodable {
        struct Mesh: Decodable {
            struct Primitive: Decodable {
                var attributes: [String: Int]
                var indices: Int?
                var mode: Int?
            }
            var primitives: [Primitive]
        }
        struct Buffer: Decodable { var uri: String? }
        struct View: Decodable {
            var buffer: Int
            var byteOffset: Int?
            var byteStride: Int?
            var byteLength: Int
        }
        struct Accessor: Decodable {
            struct Sparse: Decodable {}
            var sparse: Sparse?
            var normalized: Bool?
            var componentType: Int
            var type: String
            var bufferView: Int
            var byteOffset: Int?
            var count: Int
        }
        struct Node: Decodable {
            var mesh: Int?
            var children: [Int]?
            var skin: Int?
            var matrix: [Float]?
            var translation: [Float]?
            var rotation: [Float]?
            var scale: [Float]?
        }
        struct Skin: Decodable { var joints: [Int]; var inverseBindMatrices: Int? }
        struct Animation: Decodable {
            struct Sampler: Decodable { var input: Int; var output: Int; var interpolation: String? }
            struct Channel: Decodable {
                struct Target: Decodable { var node: Int; var path: String }
                var target: Target
                var sampler: Int
            }
            var name: String?
            var samplers: [Sampler]
            var channels: [Channel]
        }
        struct Scene: Decodable { var nodes: [Int]? }
        var nodes: [Node]?
        var skins: [Skin]?
        var animations: [Animation]?
        var scenes: [Scene]?
        var scene: Int?
        var buffers: [Buffer]
        var bufferViews: [View]
        var accessors: [Accessor]
        var meshes: [Mesh]
    }

    /// Accept non-sparse, indexed and unindexed triangle primitives. Check offsets
    /// against their views before adding them, including interleaved vertex data.
    static func glb(_ data: Data) throws -> Data { try glbAsset(data).bytes }

    static func glbAsset(_ data: Data) throws -> EditorAsset {
        guard (32...16_777_216).contains(data.count) else { throw invalid }
        return try data.withUnsafeBytes { raw in
            func word(_ index: Int) -> Int {
                Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: index, as: UInt32.self)))
            }
            guard word(0) == 0x46546c67, word(4) == 2, word(8) == data.count,
                  word(16) == 0x4e4f534a, word(12) <= min(2_097_152, data.count - 28) else { throw invalid }
            let end = 20 + word(12)
            let base = end + 8
            guard word(end+4) == 0x004e4942, word(end) == data.count - base else { throw invalid }
            let file = try JSONDecoder().decode(GLTF.self, from: data.subdata(in: 20..<end))
            guard file.buffers.count == 1, file.buffers[0].uri == nil else { throw invalid }
            return try EditorGLB(file: file, bytes: UnsafeRawBufferPointer(rebasing: raw[base...])).load()
        }
    }
}
