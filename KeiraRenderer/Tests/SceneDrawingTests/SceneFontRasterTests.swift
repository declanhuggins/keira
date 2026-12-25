// SPDX-License-Identifier: MIT
import CoreText
import SceneFontRaster
@testable import SceneDrawing
import XCTest

final class SceneFontRasterTests: XCTestCase {
    private func context() throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    func testInvalidFontKeepsSurfaceAvailableForCoreText() throws {
        let bitmap = try context()
        let buffer = try XCTUnwrap(bitmap.data)
        memset(buffer, 23, 4096)
        XCTAssertFalse(KeiraDrawGlyphRun(bitmap, Data([1, 2, 3]) as CFData, 20, [1], [.zero],
                                          [73], 1, 0, 16, 16, false))
        XCTAssertTrue(UnsafeRawBufferPointer(start: buffer, count: 4096).allSatisfy { $0 == 23 })
    }

    #if KEIRA_FREETYPE
    // Original two-rectangle TrueType fixture, 1000 units per em.
    // I spans 0...300 and W spans -200...300. Both have a height of 700.
    private let rectangles = """
        AAEAAAAKAIAAAwAgT1MvMkUpRK8AAAEoAAAAYGNtYXAAdwCYAAABkAAAADxnbHlmgl3ZJgAAAdQAAAAyaGVhZC4J9JYA
        AACsAAAANmhoZWED6gJaAAAA5AAAACRobXR4AfT/OAAAAYgAAAAIbG9jYQAMABkAAAHMAAAACG1heHAABQAGAAABCAAA
        ACBuYW1luzvJCgAAAggAAABRcG9zdAADAAAAAAJcAAAAIAABAAAAAQAANyrhCl8PPPUAAwPoAAAAAOdH2H0AAAAA50fY
        ff84AAABLAK8AAAAAwACAAAAAAAAAAEAAAOE/5wAAAH0/zgAyAEsAAEAAAAAAAAAAAAAAAAAAAABAAEAAAADAAQAAQAA
        AAAAAgAAAAAAAAAAAAAAAAAAAAAAAwH0AZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAA
        AAAAAAAAAAAAPz8/PwAAAEkAVwOE/5wAAAOEAGQAAAAAAAAAAAAAAAAAAAAgAAAB9AAAAAD/OAAAAAIAAAADAAAAFAAD
        AAEAAAAUAAQAKAAAAAYABAABAAIASQBX//8AAABJAFf///+4/6sAAQAAAAAAAAAAAAAADAAZAAEAAAAAASwCvAADAAAx
        ESERASwCvP1EAAH/OAAAASwCvAADAAAjESERyAH0Arz9RAAAAAAAAAQANgABAAAAAAABAAQAAAABAAAAAAACAAUABAAD
        AAEECQABAAgACQADAAEECQACAAoAEVRlc3RQbGFpbgBUAGUAcwB0AFAAbABhAGkAbgAAAAADAAAAAAAAAAAAAAAAAAAA
        AAAAAAAAAAAAAAAAAAAA
        """

    func testMissingGlyphAndSpacesUseTheSameFace() throws {
        let bytes = try XCTUnwrap(Data(base64Encoded: rectangles, options: .ignoreUnknownCharacters))
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let face = try XCTUnwrap(CGFont(provider))
        let font = CTFontCreateWithGraphicsFont(face, 50, nil, nil)
        let text = "I°  W"
        let string = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ])
        let label = try XCTUnwrap(SceneGlyphLine(CTLineCreateWithAttributedString(string),
                                                text: text, font: font, alignment: "center"))
        XCTAssertEqual(label.glyphs, [1, 0, 0, 0, 2])
        XCTAssertEqual(label.positions[1].x - label.positions[0].x, 25)
        let fallback = CTFontCreateWithName("ArialMT" as CFString, 50, nil)
        var code: UniChar = 176
        var glyph: CGGlyph = 0
        XCTAssertTrue(CTFontGetGlyphsForCharacters(fallback, &code, &glyph, 1))
        let width = CTFontGetAdvancesForGlyphs(fallback, .horizontal, &glyph, nil, 1)
        XCTAssertEqual(label.positions[2].x - label.positions[1].x, floor(round(width * 64) / 64))
        let bitmap = try context()
        XCTAssertTrue(KeiraDrawGlyphRun(bitmap, bytes as CFData, 30, [0], [.zero],
                                         [code], 1, 0, 16, 16, false))
        let pixels = UnsafeRawBufferPointer(start: try XCTUnwrap(bitmap.data), count: 4096)
        XCTAssertTrue(pixels.contains { $0 > 0 })
    }

    func testOddWidthSamplesAndNegativeBearing() throws {
        let bytes = try XCTUnwrap(Data(base64Encoded: rectangles, options: .ignoreUnknownCharacters))
        func row(_ glyph: CGGlyph, _ code: UniChar) throws -> [UInt8] {
            let bitmap = try context()
            XCTAssertTrue(KeiraDrawGlyphRun(bitmap, bytes as CFData, 30, [glyph], [.zero],
                                             [code], 1, 0, 16, 16, false))
            let buffer = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
            return (0..<32).map { buffer[12 * 128 + $0 * 4 + 3] }
        }
        let narrow = try row(1, 73)
        XCTAssertEqual(narrow[11], 127)
        XCTAssertEqual(narrow[12], 255)
        XCTAssertEqual(narrow[20], 0)
        let wide = try row(2, 87)
        XCTAssertEqual(wide.firstIndex(of: 255), 9)
        XCTAssertEqual(wide.lastIndex(of: 255), 22)
    }
    #endif
}
