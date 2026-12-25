// SPDX-License-Identifier: MIT
import XCTest
@testable import KeiraSceneProvider

final class SpectrumUpdateTests: XCTestCase {
    func testOriginalPacketAndOptionalPeakExtension() throws {
        var bytes = Data(repeating: 0, count: 128)
        bytes[0] = 255
        bytes[127] = 128
        let legacy = try JSONDecoder().decode(SpectrumUpdate.self, from: JSONEncoder().encode(["bins": bytes]))
        XCTAssertEqual(legacy.levels?.first, 1)
        var peaks = Data(repeating: 0, count: 128)
        peaks[0] = 255
        let message = try JSONEncoder().encode(["bins": bytes, "peaks": peaks])
        let result = try XCTUnwrap(JSONDecoder().decode(SpectrumUpdate.self, from: message).levels)
        XCTAssertEqual(result.count, 128)
        XCTAssertEqual(result[0], 6)
        XCTAssertEqual(result[127], Float(128) / 255)
        peaks[127] = 1
        XCTAssertNil(SpectrumUpdate(bins: bytes, peaks: peaks).levels)
        XCTAssertNil(SpectrumUpdate(bins: bytes, peaks: Data()).levels)
        XCTAssertNil(SpectrumUpdate(bins: Data(), peaks: nil).levels)
    }
}
