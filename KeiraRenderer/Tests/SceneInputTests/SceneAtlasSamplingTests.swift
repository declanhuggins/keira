// SPDX-License-Identifier: MIT

import Foundation
import SceneInput
import XCTest

final class SceneAtlasSamplingTests: XCTestCase {
    func testPreferredDivisorReservesRoomBeforeFullAtlasWouldExhaustTheBudget() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        let original = 1024 * 1024 * 4
        let excess = original - 4 - 5 - 19
        var payload = Data([0x4f, 10, 20, 30, 255, 4, 0])
        payload += Data(repeating: 255, count: excess / 255)
        payload += Data([UInt8(excess % 255), 0x50, 255, 10, 20, 30, 255])
        try directory.write("sheet.tex", atlas(payload, width: 1024, height: 1024, format: 0, raw: UInt32(original)))
        guard case let .texture(sheet) = try archive.visual(at: "sheet", decodedByteLimit: original,
                                                            preferredDivisor: 2) else { return XCTFail() }
        XCTAssertEqual(sheet.frames.first?.displaySize, CGSize(width: 1024, height: 1024))
        XCTAssertEqual(sheet.images.first?.width, 512)
        XCTAssertEqual(sheet.images.first?.height, 512)
    }

    func testOverlappingMatchCrossesMultipleHistoryWindows() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        let original = 512 * 128 * 4
        // A four-byte pattern, repeated with an overlapping match until
        // only five literal bytes remain. The offset crosses row groups.
        var payload = Data([0x4f, 37, 83, 242, 255, 4, 0])
        let extensionCount = original - 4 - 5 - 19
        payload += Data(repeating: 255, count: extensionCount / 255)
        payload += Data([UInt8(extensionCount % 255), 0x50, 255, 37, 83, 242, 255])
        func write(_ bytes: Data) throws {
            try directory.write("sheet.tex", atlas(bytes, width: 512, height: 128, format: 0, raw: UInt32(original)))
        }
        try write(payload)
        for step in [2, 4] {
            let budget = original / (step * step)
            guard case let .texture(sheet) = try archive.visual(at: "sheet", decodedByteLimit: budget) else {
                return XCTFail("Expected sprite atlas")
            }
            let page = try XCTUnwrap(sheet.images.first)
            XCTAssertEqual(sheet.frames.first?.displaySize, CGSize(width: 512, height: 128))
            XCTAssertEqual(page.width, 512 / step)
            XCTAssertEqual(page.height, 128 / step)
            let pixels = try XCTUnwrap(page.dataProvider?.data) as Data
            XCTAssertEqual(pixels.count, budget)
            let expected = Data([37, 83, 242, 255])
            XCTAssertEqual(pixels.prefix(4), expected)
            XCTAssertEqual(pixels.suffix(4), expected)
        }
        XCTAssertThrowsError(try archive.visual(at: "sheet", decodedByteLimit: original / 16 - 1))
        var badOffset = payload
        badOffset[5] = 0
        var outsideHistory = payload
        outsideHistory[5] = 8
        var overrun = payload
        overrun[overrun.endIndex - 7] += 1
        for invalid in [badOffset, outsideHistory, overrun, payload.dropLast(), payload + Data([0])] {
            try write(invalid)
            XCTAssertThrowsError(try archive.visual(at: "sheet", decodedByteLimit: original / 4))
        }
    }

    func testSampledBC1MatchesFullPageTexelCenters() throws {
        let directory = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: directory.write("scene.json", "{}"))
        let block = Data([0, 248, 31, 0, 0, 0xe4, 0, 0x1b])
        try directory.write("sheet.tex", atlas(block, width: 4, height: 4, format: 7))
        let full = try XCTUnwrap(archive.texture(at: "sheet").images.first?.dataProvider?.data) as Data
        guard case let .texture(sheet) = try archive.visual(at: "sheet", decodedByteLimit: 16) else {
            return XCTFail("Expected sprite atlas")
        }
        let compact = try XCTUnwrap(sheet.images.first?.dataProvider?.data) as Data
        let expected = [5, 7, 13, 15].reduce(into: Data()) { $0 += full[4 * $1..<4 * $1 + 4] }
        XCTAssertEqual(compact, expected)
    }

    private func atlas(_ payload: Data, width: UInt32, height: UInt32, format: UInt32, raw: UInt32 = 0) -> Data {
        var file = Data("TEXV0005\0TEXI0001\0".utf8) + words(format, 4, width, height, width, height, 0)
        file += Data("TEXB0003\0".utf8) + words(1, .max, 1, width, height, raw > 0 ? 1 : 0, raw, UInt32(payload.count))
        file += payload + Data("TEXS0003\0".utf8) + words(1, width, height)
        file += words(0, Float(0.1).bitPattern, 0, 0, Float(width).bitPattern, 0, 0, Float(height).bitPattern)
        return file
    }
}
