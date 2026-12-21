import XCTest
import zlib
@testable import KEIRA

final class EditorFBXTests: XCTestCase {
    private struct Node {
        let name: String
        let properties: [Data]
        let children: [Node]
        init(_ name: String, _ properties: [Data] = [], _ children: [Node] = []) {
            self.name = name
            self.properties = properties
            self.children = children
        }
    }

    private func bytes<T>(_ value: T) -> Data {
        withUnsafeBytes(of: value) { Data($0) }
    }

    private func string(_ text: String) -> Data {
        Data([83]) + bytes(UInt32(text.utf8.count)) + Data(text.utf8)
    }

    private func id(_ value: Int64) -> Data { Data([76]) + bytes(value) }
    private func scalar(_ value: Double) -> Data { Data([68]) + bytes(value) }

    private func array<T>(_ values: [T], type: UInt8, compressed: Bool) throws -> Data {
        let input = values.withUnsafeBytes { Data($0) }
        var body = input
        if compressed {
            var count = compressBound(uLong(input.count))
            var output = Data(count: Int(count))
            let result = output.withUnsafeMutableBytes { dest in
                input.withUnsafeBytes { raw in
                    compress2(dest.bindMemory(to: UInt8.self).baseAddress, &count,
                              raw.bindMemory(to: UInt8.self).baseAddress, uLong(input.count), 6)
                }
            }
            XCTAssertEqual(result,Z_OK)
            body = Data(output.prefix(Int(count)))
        }
        let dimensions: [UInt32] = [UInt32(values.count),compressed ? 1 : 0,UInt32(body.count)]
        return Data([type]) + dimensions.withUnsafeBytes { Data($0) } + body
    }

    private func file(version: UInt32 = 7400, compressed: Bool = false, extra: [Node] = [],
                      face: [Int32] = [0,1,2,-4], rotation: Double = 90, parent: Int64 = 0) throws -> Data {
        let wide = version >= 7500
        let length = wide ? 25 : 13
        func field(_ value: Int) -> Data { wide ? bytes(UInt64(value)) : bytes(UInt32(value)) }
        var data = Data("Kaydara FBX Binary  \0\u{1a}\0".utf8) + bytes(version)
        func emit(_ node: Node) {
            let start = data.count
            data += field(0)
            data += field(node.properties.count)
            data += field(node.properties.reduce(0) { $0 + $1.count })
            data.append(UInt8(node.name.utf8.count))
            data += Data(node.name.utf8)
            for property in node.properties { data += property }
            if !node.children.isEmpty {
                for child in node.children { emit(child) }
                data += Data(count:length)
            }
            let end = data.count
            data.replaceSubrange(start..<(start + (wide ? 8 : 4)), with:field(end))
        }
        let points: [Double] = [0,0,0, 4,0,0, 4,2,0, 0,2,0]
        let mesh = Node("Geometry", [id(1),string("Quad"),string("Mesh")], [
            Node("Vertices", [try array(points,type:100,compressed:compressed)]),
            Node("PolygonVertexIndex", [try array(face,type:105,compressed:compressed)])
        ])
        let rotationProperty = Node("P", [string("Lcl Rotation"),string("Lcl Rotation"),string(""),string("A"),
                                          scalar(0),scalar(0),scalar(rotation)])
        let model = Node("Model",[id(2),string("Object"),string("Mesh")],[Node("Properties70",[],[rotationProperty])])
        // Resource references are opaque. There is no dependency on these files.
        let texture = Node("Texture",[],[Node("FileName",[string("../../missing.png")])])
        emit(Node("Objects",[],[mesh,model,texture] + extra))
        emit(Node("Connections",[],[Node("C",[string("OO"),id(1),id(2)]),Node("C",[string("OO"),id(2),id(parent)])]))
        data += Data(count:length)
        return data
    }

    func testBothHeaderWidthsAndCompressedGeometryProduceIdenticalTransformedTriangles() throws {
        let narrow = try EditorFBX.mesh(file())
        let wide = try EditorFBX.mesh(file(version:7500,compressed:true))
        XCTAssertEqual(narrow,wide)
        XCTAssertEqual(wide.count,EditorMesh.triangleBytes*2)
        try EditorMesh.validate(wide)
        let first = wide.withUnsafeBytes { raw in
            (raw.loadUnaligned(as:Float.self),raw.loadUnaligned(fromByteOffset:4,as:Float.self))
        }
        XCTAssertEqual(first.0,1 / sqrt(Float(5)),accuracy:0.0001)
        XCTAssertEqual(first.1,-2 / sqrt(Float(5)),accuracy:0.0001)
        XCTAssertEqual(try EditorFBX.mesh(file(face:[0,1,-3])).count,EditorMesh.triangleBytes)
    }

    func testRejectsUnsupportedModelsAndCorruptHierarchies() throws {
        XCTAssertThrowsError(try EditorFBX.mesh(Data("; FBX 7.4.0 project".utf8)))
        XCTAssertThrowsError(try EditorFBX.mesh(file(version:7300)))
        XCTAssertThrowsError(try EditorFBX.mesh(file(face:[0,1,2])))
        XCTAssertThrowsError(try EditorFBX.mesh(file(face:[0,1,.min])))
        XCTAssertThrowsError(try EditorFBX.mesh(file(face:[0,1,2,3,-1])))
        XCTAssertThrowsError(try EditorFBX.mesh(file(rotation:.nan)))
        XCTAssertThrowsError(try EditorFBX.mesh(file(parent:2)))
        XCTAssertThrowsError(try EditorFBX.mesh(file(parent:999)))
        for name in ["AnimationStack","AnimationCurve","Deformer","Pose"] {
            XCTAssertThrowsError(try EditorFBX.mesh(file(extra:[Node(name)]))) { error in
                XCTAssertTrue(error.localizedDescription.contains("GLB"))
            }
        }
        var nested = Node("P")
        for _ in 0..<35 { nested = Node("Properties70",[],[nested]) }
        XCTAssertThrowsError(try EditorFBX.mesh(file(extra:[nested])))
    }

    func testTruncationOversizedArrayAndBadDeflateFailClosed() throws {
        let source = try file(version:7700,compressed:true)
        for i in [0,26,40,source.count/2,source.count-1] {
            XCTAssertThrowsError(try EditorFBX.mesh(Data(source.prefix(i))))
        }
        var offset = source
        offset.replaceSubrange(27..<35,with:bytes(UInt64.max))
        XCTAssertThrowsError(try EditorFBX.mesh(offset))
        let start = try XCTUnwrap(source.range(of:Data("Vertices".utf8))?.upperBound)
        var oversized = source
        oversized.replaceSubrange((start+1)..<(start+5),with:bytes(UInt32.max))
        XCTAssertThrowsError(try EditorFBX.mesh(oversized))
        var corrupt = source
        corrupt[start+13] = 0
        XCTAssertThrowsError(try EditorFBX.mesh(corrupt))
    }
}
