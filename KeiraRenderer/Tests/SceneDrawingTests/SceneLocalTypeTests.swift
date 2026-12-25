// SPDX-License-Identifier: MIT
import CoreGraphics
import CoreText
import XCTest
@testable import SceneDrawing

final class SceneLocalTypeTests: XCTestCase {
    func testClockStylesRequireNumericContent() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 240, height: 80,
                                             bitsPerComponent: 8, bytesPerRow: 240,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        for style in [SceneClockStyle.pixel, .segments, .outline] {
            XCTAssertFalse(style.draw("", in: context))
            XCTAssertFalse(style.draw("Wed 21:00", in: context))
            XCTAssertTrue(style.draw("12:34 56:78 90", in: context))
            let image = try XCTUnwrap(context.makeImage())
            let pixels = try XCTUnwrap(image.dataProvider?.data) as Data
            XCTAssertTrue(pixels.contains { $0 != 0 })
            context.clear(CGRect(x: 0, y: 0, width: 240, height: 80))
        }
    }

    func testClockCoverageAndUnknownFaces() throws {
        XCTAssertNil(SceneLocalType.face("custom/Alcubierre.otf", size: 60))
        XCTAssertNil(SceneLocalType.face("fonts/unknown.ttf", size: 60))
        for path in ["fonts/ALCUBIERRE.otf", "fonts/Blackout 2 AM.ttf", "fonts/Segment7Standard.otf"] {
            let face = try XCTUnwrap(SceneLocalType.face(path, size: 60))
            let text = Array("0123456789:".utf16)
            var glyphs = [CGGlyph](repeating: 0, count: text.count)
            XCTAssertTrue(CTFontGetGlyphsForCharacters(face, text, &glyphs, text.count))
            XCTAssertFalse(glyphs.contains(0))
        }
    }
}
