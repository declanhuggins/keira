// SPDX-License-Identifier: MIT
import KEIRAAudioBridge
import XCTest

final class SceneAudioAnalysisTests: XCTestCase {
    private let silence = [Float](repeating: 0, count: 2048)

    private func tone(bin: Int, amplitude: Float = 0.0625) -> [Float] {
        (0..<2048).map { amplitude * Float(sin(Double($0 * bin) * .pi / 1024)) }
    }

    private func analyze(_ analyzer: KEIRASceneSpectrumAnalyzer, left: [Float], right: [Float],
                         sampleRate: Double = 48000) -> [Float] {
        var levels = [Float](repeating: -1, count: 128)
        XCTAssertTrue(analyzer.analyzeLeft(left, right: right, frames: 2048, sampleRate: sampleRate,
                                           values: &levels, count: 128))
        XCTAssertTrue(levels.allSatisfy { (0...6).contains($0) })
        return levels
    }

    func testSuddenAccentInQuietBandsExceedsUnityThenSettlesWithoutCrossTalk() {
        let analyzer = KEIRASceneSpectrumAnalyzer()
        let bass = tone(bin: 3), treble = tone(bin: 81)
        for _ in 0..<90 { _ = analyze(analyzer, left: bass, right: silence) }
        let accent = analyze(analyzer, left: silence, right: treble)
        XCTAssertGreaterThan(accent[64 + 38], 1)
        XCTAssertLessThan(accent[38], 0.01)
        var output = accent
        for _ in 0..<90 { output = analyze(analyzer, left: silence, right: treble) }
        XCTAssertEqual(output.max()!, 1, accuracy: 0.01)
        for _ in 0..<45 { _ = analyze(analyzer, left: silence, right: silence) }
        XCTAssertLessThanOrEqual(analyze(analyzer, left: silence, right: treble).max()!, 1)
    }

    func testDCRemovalAndStereoPeakFollower() {
        let analyzer = KEIRASceneSpectrumAnalyzer()
        let dc = [Float](repeating: 0.125, count: 2048)
        let quiet = analyze(analyzer, left: dc, right: silence)
        XCTAssertEqual(quiet.max(), 0)
        let bass = tone(bin: 3)
        let treble = tone(bin: 81, amplitude: 0.015625)
        let first = analyze(analyzer, left: bass, right: treble)
        XCTAssertGreaterThan(first[2], 0)
        XCTAssertLessThan(first[2], 0.05)
        var levels = first
        for _ in 1..<60 { levels = analyze(analyzer, left: bass, right: treble) }
        XCTAssertEqual(levels[2], 1, accuracy: 0.01)
        XCTAssertEqual(levels[64 + 38], 0.5, accuracy: 0.01)
        XCTAssertLessThan(levels[64 + 2], 0.01)
        XCTAssertLessThan(levels[38], 0.01)

        let release = analyze(analyzer, left: silence, right: silence)
        XCTAssertEqual(release[2], exp(-1 / (30 * 0.020)), accuracy: 0.01)
        for _ in 0..<30 { levels = analyze(analyzer, left: silence, right: silence) }
        XCTAssertLessThan(levels.max()!, 0.001)
        let resumed = analyze(analyzer, left: bass, right: silence)
        XCTAssertEqual(resumed[2], 1 - exp(-1 / (30 * 0.012)), accuracy: 0.01)
    }

    func testChangingDeviceRatePreservesFrequencyAndRejectsInvalidBuffers() {
        let analyzer = KEIRASceneSpectrumAnalyzer()
        let at48 = analyze(analyzer, left: tone(bin: 40), right: silence)
        let at96 = analyze(analyzer, left: tone(bin: 20), right: silence, sampleRate: 96000)
        XCTAssertEqual(at48.firstIndex(of: at48.max()!), 32)
        XCTAssertEqual(at96.firstIndex(of: at96.max()!), 32)
        var levels = [Float](repeating: -1, count: 128)
        for (frames, rate, count) in [(2047, 48000.0, 128), (2048, .nan, 128), (2048, 48000, 127)] {
            XCTAssertFalse(analyzer.analyzeLeft(silence, right: silence, frames: UInt(frames),
                                                sampleRate: rate, values: &levels, count: UInt(count)))
        }
        XCTAssertEqual(levels, [Float](repeating: -1, count: 128))
    }
}
