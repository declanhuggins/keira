import Foundation
import simd

/// Imports geometry only. Neither format is allowed to resolve linked material
/// files, external buffers, scripts or textures. The player gets xyz + normals.
enum EditorMesh {
    static let triangleBytes = 3 * 6 * MemoryLayout<Float>.stride
    private static let invalid = EditorFailure("Use an OBJ or binary glTF 2.0 model with valid triangulatable faces and embedded positions.")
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

    private static func packed(_ vertices: [SIMD3<Float>]) throws -> Data {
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

    private struct GLTF: Decodable {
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
            var componentType: Int
            var type: String
            var bufferView: Int
            var byteOffset: Int?
            var count: Int
        }
        var buffers: [Buffer]
        var bufferViews: [View]
        var accessors: [Accessor]
        var meshes: [Mesh]
    }

    /// Accept non-sparse, indexed and unindexed triangle primitives. Check offsets
    /// against their views before adding them, including interleaved vertex data.
    static func glb(_ data: Data) throws -> Data {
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
            func access(_ id: Int, positions: Bool) throws -> (start: Int, stride: Int, bytes: Int, count: Int) {
                guard file.accessors.indices.contains(id) else { throw invalid }
                let a = file.accessors[id]
                guard a.sparse == nil, file.bufferViews.indices.contains(a.bufferView),
                      (1...limit).contains(a.count) else { throw invalid }
                let v = file.bufferViews[a.bufferView]
                let offset = v.byteOffset ?? 0, shift = a.byteOffset ?? 0
                let size: Int
                switch (a.type, a.componentType, positions) {
                case ("VEC3", 5126, true): size = 12
                case ("SCALAR", 5121, false): size = 1
                case ("SCALAR", 5123, false): size = 2
                case ("SCALAR", 5125, false): size = 4
                default: throw invalid
                }
                let stride = v.byteStride ?? size
                guard v.buffer == 0, (0...word(end)).contains(offset), v.byteLength >= size,
                      v.byteLength <= word(end) - offset, (0...v.byteLength).contains(shift),
                      (size...252).contains(stride), (a.count-1)*stride + size <= v.byteLength-shift
                else { throw invalid }
                return (base + offset + shift, stride, size, a.count)
            }
            var points: [SIMD3<Float>] = []
            for mesh in file.meshes {
                for p in mesh.primitives {
                    guard (p.mode ?? 4) == 4, let id = p.attributes["POSITION"] else { throw invalid }
                    let verts = try access(id, positions: true)
                    let indices = try p.indices.map { try access($0, positions: false) }
                    let count = indices?.count ?? verts.count
                    guard count.isMultiple(of: 3), points.count + count <= limit else { throw invalid }
                    for index in 0..<count {
                        var vertex = index
                        if let indices {
                            let at = indices.start + index * indices.stride
                            switch indices.bytes {
                            case 1: vertex = Int(raw[at])
                            case 2: vertex = Int(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt16.self)))
                            default: vertex = word(at)
                            }
                        }
                        guard vertex < verts.count else { throw invalid }
                        let start = verts.start + vertex * verts.stride
                        points.append([Float(bitPattern: UInt32(word(start))), Float(bitPattern: UInt32(word(start + 4))),
                                       Float(bitPattern: UInt32(word(start + 8)))])
                    }
                }
            }
            return try packed(points)
        }
    }
}

