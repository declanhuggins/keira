import Foundation
import simd
import zlib

/// Binary FBX 7.4–7.7, static mesh subset. The reader never interprets a
/// resource path, importer script, texture, video, material or embedded file.
/// All offsets are absolute and checked against the enclosing record.
enum EditorFBX {
    private static let invalid = EditorFailure("Use a binary FBX 7.4–7.7 file with static triangle or quad meshes and XYZ rotations.")
    private static let animated = EditorFailure("This FBX uses animation or deformation. Export a GLB with embedded transform or joint animation instead.")
    private static let magic = Data("Kaydara FBX Binary  \0\u{1a}\0".utf8)

    static func mesh(_ data: Data) throws -> Data {
        guard (40...16_777_216).contains(data.count), data.starts(with: magic) else { throw invalid }
        return try data.withUnsafeBytes { raw in
            var reader = Reader(bytes: raw)
            let version = try reader.word(UInt32.self, raw.count)
            guard (7400...7700).contains(version) else { throw invalid }
            reader.wide = version >= 7500
            return try geometry(reader.children(end: raw.count, depth: 0))
        }
    }

    private enum Value {
        case id(Int64), number(Double), text(String), array(UInt8,Data)
        var string: String? { if case .text(let s) = self { return s }; return nil }
        var integer: Int64? { if case .id(let n) = self { return n }; return nil }
        var scalar: Float? {
            switch self {
            case .id(let n): return Float(n)
            case .number(let n): return Float(n)
            default: return nil
            }
        }
    }

    private struct Node {
        let name: String
        let values: [Value]
        let children: [Node]

        func array(_ name: String) throws -> (UInt8,Data) {
            let matches = children.filter { $0.name == name }
            guard matches.count == 1, matches[0].values.count == 1,
                  case .array(let type,let bytes) = matches[0].values[0] else { throw invalid }
            return (type,bytes)
        }

        func properties() throws -> [String:[Value]] {
            var result = [String:[Value]]()
            for child in children where child.name == "Properties70" {
                for p in child.children where p.name == "P" {
                    guard let key = p.values.first?.string, result[key] == nil else { throw invalid }
                    result[key] = Array(p.values.dropFirst(4))
                }
            }
            return result
        }
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var index = 23
        var wide = false
        var remainingNodes = 50_000
        var remainingValues = 200_000
        var remainingArrayBytes = 16 * 1024 * 1024

        mutating func take(_ count: Int, _ end: Int) throws -> Int {
            guard count >= 0, count <= end - index else { throw invalid }
            defer { index += count }
            return index
        }

        mutating func word<T: FixedWidthInteger & BitwiseCopyable>(_ type: T.Type, _ end: Int) throws -> T {
            let at = try take(MemoryLayout<T>.size,end)
            return T(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: type))
        }

        mutating func field(_ end: Int) throws -> Int {
            let n: UInt64
            if wide { n = try word(UInt64.self,end) }
            else { n = UInt64(try word(UInt32.self,end)) }
            guard n <= UInt64(bytes.count) else { throw invalid }
            return Int(n)
        }

        mutating func string(_ count: Int, _ end: Int) throws -> String {
            guard count <= 65_536 else { throw invalid }
            let start = try take(count,end)
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        mutating func value(_ end: Int) throws -> Value {
            let type = try word(UInt8.self,end)
            switch type {
            case 67,66: return .id(Int64(try word(UInt8.self,end))) // C, B
            case 89: return .id(Int64(try word(Int16.self,end))) // Y
            case 73: return .id(Int64(try word(Int32.self,end))) // I
            case 76: return .id(try word(Int64.self,end)) // L
            case 70: return .number(Double(Float(bitPattern: try word(UInt32.self,end)))) // F
            case 68: return .number(Double(bitPattern: try word(UInt64.self,end))) // D
            case 83:
                let length = Int(try word(UInt32.self,end))
                return .text(try string(length,end))
            case 100,102,105: // double, float and Int32 arrays
                let count = Int(try word(UInt32.self,end))
                let encoding = try word(UInt32.self,end)
                let length = Int(try word(UInt32.self,end))
                let outputSize = count * (type == 100 ? 8 : 4)
                guard (1...900_000).contains(count), outputSize <= remainingArrayBytes, length > 0 else { throw invalid }
                remainingArrayBytes -= outputSize
                let at = try take(length,end)
                if encoding == 0 {
                    guard length == outputSize else { throw invalid }
                    return .array(type,Data(bytes[at..<index]))
                }
                guard encoding == 1 else { throw invalid }
                var output = Data(count: outputSize)
                var n = uLongf(outputSize), consumed = uLong(length)
                let input = bytes.bindMemory(to: UInt8.self).baseAddress?.advanced(by: at)
                let status = output.withUnsafeMutableBytes { raw in
                    uncompress2(raw.bindMemory(to: UInt8.self).baseAddress, &n, input, &consumed)
                }
                guard status == Z_OK, n == outputSize, consumed == length else { throw invalid }
                return .array(type,output)
            default: throw invalid
            }
        }

        private static let supported: Set<String> = ["Objects","Connections","Geometry","Model","C","Properties70",
                                                     "P","Vertices","PolygonVertexIndex","GlobalSettings"]

        mutating func children(end: Int, depth: Int) throws -> [Node] {
            guard depth <= 32 else { throw invalid }
            var nodes = [Node]()
            while index < end {
                remainingNodes -= 1
                guard remainingNodes >= 0 else { throw invalid }
                let next = try field(end), count = try field(end), length = try field(end)
                let size = Int(try word(UInt8.self,end))
                if next == 0 {
                    guard size == 0, count == 0, length == 0, depth == 0 || index == end else { throw invalid }
                    return nodes
                }
                guard next <= end, next >= index, size > 0 else { throw invalid }
                let name = try string(size,next)
                guard length <= next - index else { throw invalid }
                if name.hasPrefix("Animation") || ["Deformer","Pose","Constraint","SubDeformer"].contains(name) {
                    throw animated
                }
                guard Self.supported.contains(name) else { index = next; continue }
                guard count <= min(128,remainingValues) else { throw invalid }
                remainingValues -= count
                let stop = index + length
                var values = [Value]()
                for _ in 0..<count { values.append(try value(stop)) }
                guard index == stop else { throw invalid }
                var nested = [Node]()
                if index < next { nested = try children(end: next, depth: depth+1) }
                guard index == next else { throw invalid }
                nodes.append(Node(name:name, values:values, children:nested))
            }
            throw invalid // a nonempty child list must end in a null record
        }
    }

    private struct Transform {
        let local: simd_float4x4
        let geometry: simd_float4x4

        init(_ node: Node) throws {
            let properties = try node.properties()
            if let order = properties["RotationOrder"], order.first?.scalar != 0 { throw invalid }
            func vector(_ key: String, _ fallback: Float = 0) throws -> SIMD3<Float> {
                guard let fields = properties[key] else { return .init(repeating: fallback) }
                let values = fields.compactMap(\.scalar)
                guard values.count == 3, values.allSatisfy({ $0.isFinite && abs($0) <= 1e9 }) else { throw invalid }
                return SIMD3<Float>(values)
            }
            func translate(_ v: SIMD3<Float>) -> simd_float4x4 {
                var t = matrix_identity_float4x4
                t[3] = SIMD4(v,1)
                return t
            }
            func rotate(_ v: SIMD3<Float>) -> simd_float4x4 {
                let radians = v * (Float.pi / 180)
                let x = simd_quatf(angle:radians.x,axis:[1,0,0])
                let y = simd_quatf(angle:radians.y,axis:[0,1,0])
                let z = simd_quatf(angle:radians.z,axis:[0,0,1])
                return simd_float4x4(z*y*x)
            }
            let pivot = try vector("RotationPivot"), scalePivot = try vector("ScalingPivot")
            var matrix = translate(try vector("Lcl Translation") + vector("RotationOffset") + pivot)
            matrix = matrix * rotate(try vector("PreRotation"))
            matrix = matrix * rotate(try vector("Lcl Rotation"))
            matrix = matrix * rotate(try vector("PostRotation")).transpose
            matrix = matrix * translate(try vector("ScalingOffset") + scalePivot - pivot)
            matrix = matrix * simd_float4x4(diagonal: SIMD4(try vector("Lcl Scaling",1),1))
            local = matrix * translate(-scalePivot)
            let orientation = translate(try vector("GeometricTranslation")) * rotate(try vector("GeometricRotation"))
            geometry = orientation * simd_float4x4(diagonal: SIMD4(try vector("GeometricScaling",1),1))
        }
    }

    private static func geometry(_ roots: [Node]) throws -> Data {
        let objects = roots.filter { $0.name == "Objects" }
        guard objects.count == 1 else { throw invalid }
        for node in roots where node.name == "GlobalSettings" {
            let settings = try node.properties()
            for (key,expected) in ["UpAxis":1,"UpAxisSign":1,"CoordAxis":0,"CoordAxisSign":1] {
                if let value = settings[key], value.first?.scalar != Float(expected) { throw invalid }
            }
        }
        var meshes = [Int64:Node](), models = [Int64:Transform]()
        for node in objects[0].children where node.name == "Geometry" || node.name == "Model" {
            guard let id = node.values.first?.integer, id > 0, node.values.count == 3,
                  let kind = node.values[2].string, meshes[id] == nil, models[id] == nil else { throw invalid }
            if node.name == "Geometry" {
                guard kind == "Mesh" else { throw invalid }
                meshes[id] = node
            } else {
                if kind == "LimbNode" || kind == "Root" { throw animated }
                guard models.count < 2048 else { throw invalid }
                models[id] = try Transform(node)
            }
        }
        var parents = [Int64:Int64]()
        for section in roots where section.name == "Connections" {
            for connection in section.children where connection.name == "C" && connection.values.first?.string == "OO" {
                guard connection.values.count >= 3, let child = connection.values[1].integer,
                      let parent = connection.values[2].integer else { throw invalid }
                guard meshes[child] != nil || models[child] != nil else { continue }
                guard parents[child] == nil, parent == 0 || models[parent] != nil else { throw invalid }
                parents[child] = parent
            }
        }
        var triangles = [SIMD3<Float>]()
        for id in meshes.keys.sorted() {
            guard let node = meshes[id] else { throw invalid }
            var transform = matrix_identity_float4x4
            var cursor = parents[id] ?? 0
            if let parent = models[cursor] { transform = parent.geometry }
            var seen = Set<Int64>()
            while cursor != 0 {
                guard seen.count < 64, seen.insert(cursor).inserted, let model = models[cursor] else { throw invalid }
                transform = model.local * transform
                cursor = parents[cursor] ?? 0
            }
            try append(node, transform:transform, to:&triangles)
        }
        return try EditorMesh.packed(triangles)
    }

    private static func append(_ node: Node, transform: simd_float4x4, to triangles: inout [SIMD3<Float>]) throws {
        let (kind,positions) = try node.array("Vertices")
        let (indexType,indices) = try node.array("PolygonVertexIndex")
        let size = kind == 100 ? 8 : 4
        guard kind == 100 || kind == 102, positions.count.isMultiple(of:3*size), indexType == 105 else { throw invalid }
        try positions.withUnsafeBytes { points in
            try indices.withUnsafeBytes { raw in
                var face = [SIMD3<Float>]()
                for offset in stride(from:0, to:raw.count, by:4) {
                    let end = Int(raw.loadUnaligned(fromByteOffset:offset, as:Int32.self))
                    let vertex = end < 0 ? -end-1 : end
                    guard vertex < positions.count / (size*3), face.count < 4 else { throw invalid }
                    func coordinate(_ axis: Int) -> Float {
                        let k = (vertex*3+axis)*size
                        if size == 8 { return Float(points.loadUnaligned(fromByteOffset:k, as:Double.self)) }
                        return points.loadUnaligned(fromByteOffset:k, as:Float.self)
                    }
                    let p = transform * SIMD4<Float>(coordinate(0), coordinate(1), coordinate(2), 1)
                    face.append(SIMD3(p.x,p.y,p.z))
                    if end < 0 {
                        guard face.count >= 3, triangles.count + 3*(face.count-2) <= EditorProject.maxTriangles*3 else { throw invalid }
                        for i in 2..<face.count { triangles.append(contentsOf: [face[0],face[i-1],face[i]]) }
                        face.removeAll(keepingCapacity:true)
                    }
                }
                guard face.isEmpty else { throw invalid }
            }
        }
    }
}
