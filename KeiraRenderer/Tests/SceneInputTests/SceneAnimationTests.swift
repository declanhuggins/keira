// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import SceneInput
import XCTest

final class SceneAnimationTests: XCTestCase {
    func testSameSheetAcrossThreeCoordinateVersions() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        for version in 1...3 {
            let first = frame(duration: 0.125, x: 1, y: 0, integer: version == 1)
            let second = frame(duration: 0.25, x: 0, y: 1, integer: version == 1)
            try dir.write("materials/sprite.tex", atlas(version: version, records: [first, second]))
            let result = try archive.texture(at: "sprite")
            XCTAssertEqual(result.images.count, 1)
            XCTAssertEqual(result.frames.map(\.duration), [0.125, 0.25])
            XCTAssertEqual(result.frames.map(\.imageIndex), [0, 0])
            XCTAssertEqual(result.frames.map(\.rect), [
                CGRect(x: 1, y: 0, width: 1, height: 1),
                CGRect(x: 0, y: 1, width: 1, height: 1)
            ])
            XCTAssertThrowsError(try archive.image(at: "sprite"))
        }
    }

    func testMultiplePagesAndReusedFrame() throws {
        let dir = try FixtureDirectory()
        let first = frame(page: 1)
        let file = atlas(pages: 2, records: [first, frame(page: 0), first])
        let archive = try SceneArchive(manifestURL: dir.write("scene.pkg", package([
            ("scene.json", Data("{}".utf8)), ("materials/blink.tex", file)
        ])))
        let result = try archive.texture(at: "blink")
        XCTAssertEqual(result.images.count, 2)
        XCTAssertEqual(result.frames.map(\.imageIndex), [1, 0, 1])
        let page = try XCTUnwrap(result.images.last)
        XCTAssertEqual(page.width, 2)
        XCTAssertEqual(page.height, 2)
        XCTAssertEqual((try XCTUnwrap(page.dataProvider?.data) as Data).first, 1)
    }

    func testRejectsInvalidCoordinatesDurationsAndCounts() throws {
        let dir = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: dir.write("scene.json", "{}"))
        let bad = [
            frame(page: 1), frame(page: .max), frame(duration: 0), frame(duration: -1),
            frame(duration: .nan), frame(duration: .infinity), frame(duration: 4000),
            frame(x: .nan), frame(y: -.infinity), frame(x: -1), frame(y: 2),
            frame(x: 0.5), frame(width: 0), frame(width: 2), frame(shear: 1)
        ]
        var invalid = bad.map { atlas(records: [$0]) }
        invalid.append(atlas(records: []))
        invalid.append(atlas(version: 4, records: [frame()]))
        invalid.append(atlas(records: [frame()]).dropLast())
        invalid.append(atlas(records: []).dropLast(21)) // Animated flag with no TEXS section
        invalid.append(atlas(records: Array(repeating: frame(), count: 4097)))
        invalid.append(atlas(pages: 17, records: [frame()]))
        for (index, data) in invalid.enumerated() {
            try dir.write("sprite.tex", data)
            XCTAssertThrowsError(try archive.texture(at: "sprite.tex"), "case \(index)")
        }
    }

    private func atlas(version: Int = 3, pages: Int = 1, records: [Data]) -> Data {
        var file = Data("TEXV0005\0TEXI0001\0".utf8)
        file += words(0, 4, 2, 2, 2, 2, 0)
        file += Data("TEXB0003\0".utf8)
        file += words(UInt32(pages), .max)
        for page in 0..<pages {
            file += words(1, 2, 2, 0, 0, 16)
            file += Data(repeating: UInt8(page), count: 16)
        }
        file += Data("TEXS000\(version)\0".utf8)
        file += words(UInt32(records.count))
        if version == 3 { file += words(1, 1) }
        for record in records { file += record }
        return file
    }

    private func frame(
        page: UInt32 = 0, duration: Float = 0.1, x: Float = 0, y: Float = 0,
        width: Float = 1, shear: Float = 0, integer: Bool = false
    ) -> Data {
        var record = words(page, duration.bitPattern)
        for value in [x, y, width, shear, 0, 1] {
            record += words(integer ? UInt32(value) : value.bitPattern)
        }
        return record
    }
}
