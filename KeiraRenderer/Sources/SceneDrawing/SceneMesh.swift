// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Interleaved attributes match the fixed vertex shader. A face without normals
/// gets its own planar normal, so the importer also works with simple OBJ exports.
struct MeshVertex {
    var position: SIMD4<Float>
    var normal: SIMD4<Float>
    var uv: SIMD4<Float>

    init(_ point: SIMD3<Float>, _ normal: SIMD3<Float> = .zero, _ uv: SIMD2<Float> = .zero) {
        position = SIMD4(point, 1)
        self.normal = SIMD4(normal, 0)
        self.uv = SIMD4(uv.x, uv.y, 0, 0)
    }

    var point: SIMD3<Float> { SIMD3(position.x, position.y, position.z) }
}

struct SceneMesh {
    static let vertexLimit = 300_000
    let vertices: [MeshVertex]
    let lower: SIMD3<Float>
    let upper: SIMD3<Float>
    private(set) var imagePlaneSize: CGSize?
    var center: SIMD3<Float> { (upper + lower) / 2 }
    var size: SIMD3<Float> { upper - lower }

    init(vertices: [MeshVertex]) throws {
        guard !vertices.isEmpty, vertices.count.isMultiple(of: 3), vertices.count <= Self.vertexLimit else {
            throw SceneDrawingError.invalid("mesh triangle count")
        }
        var lower = vertices[0].point, upper = lower
        var valid: [MeshVertex] = []
        valid.reserveCapacity(vertices.count)
        for start in stride(from: 0, to: vertices.count, by: 3) {
            let origin = vertices[start].point
            let normal = simd_cross(vertices[start + 1].point - origin, vertices[start + 2].point - origin)
            guard simd_length_squared(normal) > 1e-20 else { continue }
            let face = SIMD4(simd_normalize(normal), 0)
            for index in start..<(start + 3) {
                var vertex = vertices[index]
                lower = simd_min(lower, vertex.point)
                upper = simd_max(upper, vertex.point)
                vertex.normal = simd_length_squared(vertex.normal) < 1e-20 ? face : simd_normalize(vertex.normal)
                valid.append(vertex)
            }
        }
        guard !valid.isEmpty else { throw SceneDrawingError.invalid("degenerate mesh") }
        self.lower = lower
        self.upper = upper
        self.vertices = valid
    }

    static func plane(size: CGSize, anchor: CGPoint) throws -> SceneMesh {
        let x = Float(size.width), y = Float(size.height)
        let left = -Float(anchor.x) * x, bottom = -Float(anchor.y) * y
        func corner(_ u: Float, _ v: Float) -> MeshVertex {
            MeshVertex(SIMD3(left + u * x, bottom + v * y, 0), SIMD3(0, 0, 1), SIMD2(u, v))
        }
        var plane = try SceneMesh(vertices: [corner(0, 0), corner(1, 0), corner(1, 1),
                                            corner(1, 1), corner(0, 1), corner(0, 0)])
        plane.imagePlaneSize = size
        return plane
    }

    /// Public SceneScript interleaved mesh layout, position + normal + UV.
    init(inline spec: Object) throws {
        guard let values = spec["vertices"] as? [NSNumber], !values.isEmpty,
              values.count.isMultiple(of: 8), values.count <= Self.vertexLimit * 8,
              let indices = spec["indices"] as? [NSNumber], indices.count <= Self.vertexLimit else {
            throw SceneDrawingError.invalid("indexed mesh")
        }
        var vertices: [MeshVertex] = []
        vertices.reserveCapacity(indices.count)
        for index in indices {
            guard let i = Int(exactly: index.doubleValue), (0..<(values.count / 8)).contains(i) else {
                throw SceneDrawingError.invalid("mesh index")
            }
            let a = 8 * i
            let floats = values[a..<(a + 8)].map(\.floatValue)
            guard floats.allSatisfy({ abs($0) <= 1_000_000 }) else { throw SceneDrawingError.invalid("mesh attribute") }
            vertices.append(MeshVertex(SIMD3(floats[0], floats[1], floats[2]), SIMD3(floats[3], floats[4], floats[5]),
                                       SIMD2(floats[6], floats[7])))
        }
        try self.init(vertices: vertices)
    }

    /// Parse geometry from validated archive bytes. Do not let model metadata
    /// open companion files, execute statements or resolve external URLs.
    init(obj data: Data) throws {
        guard data.count <= 16_777_216, let text = String(data: data, encoding: .utf8) else {
            throw SceneDrawingError.budget("OBJ size or encoding")
        }
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
        var coordinates: [SIMD2<Float>] = []
        var triangles: [MeshVertex] = []
        func scalar(_ field: Substring) throws -> Float {
            guard let number = Float(field), abs(number) <= 1_000_000 else {
                throw SceneDrawingError.invalid("OBJ attribute")
            }
            return number
        }
        func read<T>(_ values: [T], _ field: Substring) throws -> T {
            guard let index = Int(field), index != 0 else { throw SceneDrawingError.invalid("OBJ index") }
            let resolved = index > 0 ? index - 1 : values.count + index
            guard values.indices.contains(resolved) else { throw SceneDrawingError.invalid("OBJ index") }
            return values[resolved]
        }
        var remainder = text[...]
        while !remainder.isEmpty {
            let end = remainder.firstIndex(where: \.isNewline) ?? remainder.endIndex
            let line = remainder[..<end]
            remainder = remainder[end...].dropFirst()
            guard line.utf8.count <= 16_384 else { throw SceneDrawingError.budget("OBJ line length") }
            let tokens = line.prefix(while: { $0 != "#" }).split(whereSeparator: \.isWhitespace)
            guard let head = tokens.first else { continue }
            switch head {
            case "v", "vn":
                guard tokens.count == 4 else { throw SceneDrawingError.invalid("OBJ vector") }
                let vector = try SIMD3(scalar(tokens[1]), scalar(tokens[2]), scalar(tokens[3]))
                if head == "vn" { normals.append(vector) } else { positions.append(vector) }
            case "vt":
                guard tokens.count == 3 || tokens.count == 4 else { throw SceneDrawingError.invalid("OBJ UV") }
                coordinates.append(try SIMD2(scalar(tokens[1]), scalar(tokens[2])))
            case "f":
                guard (4...129).contains(tokens.count),
                      triangles.count + (tokens.count - 3) * 3 <= Self.vertexLimit else {
                    throw SceneDrawingError.budget("OBJ faces")
                }
                var polygon: [MeshVertex] = []
                for token in tokens.dropFirst() {
                    let indices = token.split(separator: "/", omittingEmptySubsequences: false)
                    guard (1...3).contains(indices.count) else { throw SceneDrawingError.invalid("OBJ face") }
                    let point = try read(positions, indices[0])
                    let uv = try indices.count > 1 && !indices[1].isEmpty ? read(coordinates, indices[1]) : .zero
                    let normal = try indices.count > 2 && !indices[2].isEmpty ? read(normals, indices[2]) : .zero
                    polygon.append(MeshVertex(point, normal, uv))
                }
                for i in 2..<polygon.count {
                    triangles.append(contentsOf: [polygon[0], polygon[i - 1], polygon[i]])
                }
            case "g", "o", "s": continue
            default: throw SceneDrawingError.unsupported("OBJ directive \(head.prefix(40))")
            }
            guard positions.count <= Self.vertexLimit, coordinates.count <= Self.vertexLimit,
                  normals.count <= Self.vertexLimit else { throw SceneDrawingError.budget("OBJ attributes") }
        }
        try self.init(vertices: triangles)
    }
}
