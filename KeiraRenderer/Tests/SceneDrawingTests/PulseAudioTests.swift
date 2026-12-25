// SPDX-License-Identifier: MIT
import XCTest
import SceneInput
@testable import SceneDrawing

final class PulseAudioTests: XCTestCase {
    func testMissingFieldsOnlyBlockActiveEffects() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try Data("{}".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let archive = try SceneArchive(manifestURL: file, requireOriginalFields: true)
        let resources = SceneResources(archive)
        func make(_ kind: SurfaceEffect.Kind, _ parameters: Object, _ field: String) throws {
            let pass: Object = ["constantshadervalues": parameters, "textures": [NSNull(), field] as [Any]]
            _ = try SurfaceEffect(kind: kind, passes: [pass], bindings: Bindings([:]), resources: resources)
        }
        try make(.pulse, ["noiseamount": 0], "util/noise")
        XCTAssertThrowsError(try make(.pulse, ["noiseamount": 0.5], "util/noise"))
        XCTAssertThrowsError(try make(.pulse, ["noiseamount": 0], "custom/missing"))
        try make(.shine, ["rayintensity": 0], "")
        try make(.godrays, ["noiseamount": 0], "")
        XCTAssertThrowsError(try make(.shine, ["noiseamount": 0.5], ""))
    }

    func testPulseExportRevisionsKeepIndependentPhaseAndNoiseTiming() {
        let early = PulseTiming(pair: "d2d7d09e42add3b9045c8ef182ad53e142bac594f89f79acbc3915ed76ad641c")
        let middle = PulseTiming(pair: "ac951018eece7dd0306eb317e97a8e98f9ecb16b229fba47442ef682c156e316")
        let current = PulseTiming(pair: nil)
        XCTAssertEqual(early.defaultNoiseSpeed, 0.1)
        XCTAssertEqual(middle.defaultNoiseSpeed, 0.5)
        XCTAssertEqual(early.phaseOffset, .pi / 2)
        XCTAssertEqual(middle.phaseOffset, early.phaseOffset)
        XCTAssertEqual(current.phaseOffset, 0)
        XCTAssertEqual(PulseTiming(pair: "unknown"), current)
        XCTAssertEqual(early.noiseVelocity(speed: 0.05).x, 0.05)
        XCTAssertEqual(early.noiseVelocity(speed: 0.05).y, -0.01665, accuracy: 0.000001)
        XCTAssertEqual(middle.noiseVelocity(speed: 0.05), current.noiseVelocity(speed: 0.05))
        XCTAssertEqual(current.noiseVelocity(speed: 0.05).x, 0.05 / 12, accuracy: 0.000001)
    }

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
