import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import KEIRA

@MainActor
final class EditorPaintedMaskTests: XCTestCase {
    private func photo(width: Int = 128, height: Int = 96, alpha: CGFloat = 1) throws -> EditorProject {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: alpha)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        var layer = EditorLayer.make(.image)
        let id = UUID()
        layer.asset = id
        return EditorProject(scene: EditorScene(layers: [layer]),
                             assets: [id.uuidString: EditorAsset(kind: .image, bytes: bytes as Data)])
    }

    private func pixel(_ mask: EditorPaintedMask, _ x: Int = 32, _ y: Int = 24) throws -> UInt8 {
        let image = mask.image
        let data = try XCTUnwrap(image.dataProvider?.data)
        return try XCTUnwrap(CFDataGetBytePtr(data))[y * image.bytesPerRow + x]
    }

    func testClickContinuousStrokeOrientationAndUndoRedo() throws {
        let project = try photo()
        let mask = try EditorPaintedMask(project: project, layerID: project.scene.layers[0].id)
        XCTAssertEqual(try pixel(mask), 255)
        mask.paint(CGPoint(x: 0.25, y: 0.25), diameter: 12, reveal: false)
        mask.endStroke()
        XCTAssertEqual(try pixel(mask), 0)
        XCTAssertEqual(try pixel(mask, 32, 72), 255)
        mask.paint(CGPoint(x: 0.25, y: 0.75), diameter: 8, reveal: false)
        mask.paint(CGPoint(x: 0.75, y: 0.75), diameter: 8, reveal: false)
        mask.endStroke()
        XCTAssertEqual(try pixel(mask, 64, 72), 0)
        mask.undo()
        XCTAssertEqual(try pixel(mask, 64, 72), 255)
        XCTAssertEqual(try pixel(mask), 0)
        mask.redo()
        XCTAssertEqual(try pixel(mask, 64, 72), 0)
        mask.fill(reveal: false)
        mask.paint(CGPoint(x: 0.25, y: 0.25), diameter: 8, reveal: true, amount: 0.25)
        mask.paint(CGPoint(x: 0.30, y: 0.25), diameter: 8, reveal: true, amount: 0.25)
        mask.endStroke()
        XCTAssertEqual(Int(try pixel(mask)), 64, accuracy: 1)
        mask.paint(CGPoint(x: 0.25, y: 0.25), diameter: 8, reveal: true)
        mask.endStroke()
        XCTAssertEqual(try pixel(mask), 255)
        XCTAssertEqual(try pixel(mask, 64, 72), 0)
    }

    func testPaintedMaskReopensAndReusesPrivateRowButNeverChangesSharedArt() throws {
        let original = try photo()
        let id = original.scene.layers[0].id
        let mask = try EditorPaintedMask(project: original, layerID: id)
        mask.paint(CGPoint(x: 0.25, y: 0.25), diameter: 12, reveal: false)
        mask.endStroke()
        let painted = try original.applying(mask: mask, to: id)
        XCTAssertEqual(painted.scene.layers.count, 2)
        XCTAssertFalse(painted.scene.layers[1].visible)
        XCTAssertEqual(painted.scene.layers[1].asset, painted.scene.layers[0].mask)
        XCTAssertEqual(painted.scene.layers[0].maskChannel, .luminance)
        XCTAssertEqual(original.scene.layers[0].mask, nil)
        XCTAssertEqual(original.assets.first?.value, painted.assets[try XCTUnwrap(original.scene.layers[0].asset).uuidString])
        let copy = try JSONDecoder().decode(EditorProject.self, from: EditorFiles.encode(painted))
        let next = try EditorPaintedMask(project: copy, layerID: id)
        XCTAssertEqual(try pixel(next), 0)
        XCTAssertEqual(try pixel(next, 32, 72), 255)
        next.fill(reveal: true)
        let replaced = try copy.applying(mask: next, to: id)
        XCTAssertEqual(replaced.scene.layers.map(\.id), copy.scene.layers.map(\.id))
        XCTAssertEqual(replaced.assets.count, 2)
        var shared = copy
        var clone = shared.scene.layers[0]
        clone.id = UUID()
        shared.scene.layers.append(clone)
        let independent = try shared.applying(mask: next, to: id)
        XCTAssertEqual(independent.assets.count, 3)
        XCTAssertNotEqual(independent.scene.layers[0].mask, clone.mask)
        XCTAssertEqual(independent.scene.layers.last, clone)
        XCTAssertEqual(try pixel(EditorPaintedMask(project: independent, layerID: clone.id)), 0)
    }

    func testSessionCommitRevertsAsOneUndoAndImageSizeIsBounded() throws {
        let original = try photo(width: 4096, height: 1024)
        let session = EditorSession()
        session.newDocument()
        try session.pasteLayer(original)
        let before = session.project
        let id = try XCTUnwrap(session.selectedID)
        let mask = try EditorPaintedMask(project: before, layerID: id)
        XCTAssertEqual(mask.image.width, 2048)
        XCTAssertEqual(mask.image.height, 512)
        mask.fill(reveal: false)
        XCTAssertEqual(session.project, before)
        try session.applyPaintedMask(mask, to: id)
        XCTAssertNotNil(session.selected?.mask)
        session.undo.undo()
        XCTAssertEqual(session.project, before)
        session.undo.redo()
        XCTAssertEqual(session.project.scene.layers.count, 2)
        session.closed()
    }

    func testImportedAlphaAndInvertedLuminanceAndFullStackRejection() throws {
        var project = try photo()
        let source = try photo(alpha: 0.25)
        project.scene.layers.append(source.scene.layers[0])
        project.assets.merge(source.assets) { first, _ in first }
        let id = project.scene.layers[0].id
        project.scene.layers[0].mask = source.scene.layers[0].asset
        project.scene.layers[0].maskChannel = .alpha
        let alpha = try EditorPaintedMask(project: project, layerID: id)
        XCTAssertEqual(Int(try pixel(alpha)), 64, accuracy: 2)
        project.scene.layers[0].maskChannel = .inverted
        let inverted = try EditorPaintedMask(project: project, layerID: id)
        XCTAssertEqual(Int(try pixel(inverted)), 73, accuracy: 2)
        let output = try project.applying(mask: inverted, to: id)
        XCTAssertEqual(output.scene.layers[2], source.scene.layers[0])
        while project.scene.layers.count < EditorProject.maxLayers { project.scene.layers.append(.make(.text)) }
        XCTAssertThrowsError(try project.applying(mask: inverted, to: id))
        project.scene.layers[0].locked = true
        XCTAssertThrowsError(try EditorPaintedMask(project: project, layerID: id))
    }
}
