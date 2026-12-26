// SPDX-License-Identifier: MIT

import Foundation
@testable import SceneInput
import XCTest

final class SceneVorbisTests: XCTestCase {
    private func page(_ sequence: UInt8, _ flags: UInt8, _ packets: [Data]) -> Data {
        var header = Data("OggS".utf8) + Data([0, flags, 64]) + Data(repeating: 0, count: 7)
        header += Data([3, 0, 0, 0, sequence]) + Data(repeating: 0, count: 7)
        header.append(UInt8(packets.count))
        header.append(contentsOf: packets.map { UInt8($0.count) })
        return packets.reduce(header, +)
    }

    func testSingleStreamFramingAndCrossPageSetup() throws {
        let id = Data([1]) + Data("vorbis".utf8) + Data([0,0,0,0,2,68,172,0,0]) +
            Data(repeating: 0, count: 12) + Data([0xb8, 1])
        let comment = Data([3]) + Data("vorbis".utf8) + Data(repeating: 0, count: 9)
        let setup = Data([5]) + Data("vorbis".utf8) + Data(repeating: 0, count: 248)
        let first = page(0, 2, [id])
        let middle = page(1, 0, [comment, setup])
        let last = page(2, 5, [Data([9]), Data([4])])
        let file = first + middle + last
        XCTAssertNoThrow(try SceneVorbis.validate(file))
        for position in [0, 4, 5, 26, 27, 28, 35, 39, 56, 57, first.count + 14, first.count + 18,
                         first.count + 29, first.count + middle.count + 5] {
            var broken = file
            broken[position] = 0xff
            XCTAssertThrowsError(try SceneVorbis.validate(broken), "byte \(position)")
        }
        for length in 0..<file.count { XCTAssertThrowsError(try SceneVorbis.validate(file.prefix(length))) }
        for invalid in [Data(), Data([1])] {
            let packet = page(2, 5, [Data([9]), invalid])
            XCTAssertThrowsError(try SceneVorbis.validate(first + middle + packet))
        }
        XCTAssertThrowsError(try SceneVorbis.validate(file + file))
        XCTAssertThrowsError(try SceneVorbis.validate(first + last))
    }
}
