// SPDX-License-Identifier: MIT
import XCTest
@testable import SceneDrawing

final class PulseAudioTests: XCTestCase {
    func testInclusiveSixteenBandRangeAndChannelSelection() throws {
        var spectrum = [Float](repeating: 0, count: 128)
        spectrum[11] = 1
        spectrum[12] = 1
        spectrum[23] = 0.5
        spectrum[24] = 1
        spectrum[63] = 1
        let controls: Object = ["frequencymin": 3, "frequencymax": 5, "audiobounds": "0 1"]
        func sample(_ mode: Double) throws -> Double {
            try PulseAudio(mode: mode, parameters: controls, bindings: Bindings([:])).level(at: 0, spectrum: spectrum)
        }
        // Only the peaks of groups 3 and 5 contribute, with silent group 4
        // still counted. The left mean is 0.5 and the stereo mean is 0.25.
        XCTAssertEqual(try sample(1), 0.5)
        XCTAssertEqual(try sample(2), 0)
        XCTAssertEqual(try sample(3), 0.15625)
        spectrum[64 + 19] = 0.75
        XCTAssertEqual(try sample(2), 0.15625)
        XCTAssertThrowsError(try sample(4))
    }

    func testPulseThresholdsPrecedeExponentAndDefaultToLowFrequencies() throws {
        let pulse = try PulseAudio(mode: 3, parameters: ["audioexponent": 2], bindings: Bindings([:]))
        var spectrum = [Float](repeating: 1, count: 128)
        XCTAssertEqual(pulse.level(at: 0, spectrum: []), 0)
        XCTAssertEqual(pulse.level(at: 0, spectrum: [1]), 0)
        for i in 0..<8 {
            spectrum[i] = 0.75
            spectrum[64 + i] = 0.75
        }
        XCTAssertEqual(pulse.level(at: 0, spectrum: spectrum), 0.25)
        let top = try PulseAudio(mode: 3, parameters: ["frequencymin": 15, "frequencymax": 15],
                                 bindings: Bindings([:]))
        XCTAssertEqual(top.level(at: 0, spectrum: spectrum), 1)
        let gate = try PulseAudio(mode: 3, parameters: ["audiobounds": "0.75 0.75"], bindings: Bindings([:]))
        XCTAssertEqual(gate.level(at: 0, spectrum: spectrum), 0)
    }
}
