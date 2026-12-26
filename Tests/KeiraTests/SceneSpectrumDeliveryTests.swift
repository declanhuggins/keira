// SPDX-License-Identifier: MIT
import XCTest
@testable import Keira

@MainActor
final class SceneSpectrumDeliveryTests: XCTestCase {
    func testOffscreenPreviewIncludesFramingAndNeverInheritsPointer() async {
        var env = ["KEIRA_SCENE_PREVIEW_POINTER": "1"]
        SceneRuntimeManager.configurePreview(surface: true, pointer: false, environment: &env)
        XCTAssertNil(env["KEIRA_SCENE_PREVIEW_POINTER"])
        XCTAssertEqual(env["KEIRA_SCENE_PREVIEW_SURFACE"], "1")
        XCTAssertEqual(env["KEIRA_NATIVE_WALLPAPER_FRAME_PIXELS"], "1")
        env = [:]
        SceneRuntimeManager.configurePreview(surface: false, pointer: true, environment: &env)
        XCTAssertTrue(env.isEmpty)
    }

    func testOptInAndPlaybackAndListenerAreAllRequired() async {
        let consent = ["SCENE_AUDIO_LIVE": "1", "SCENE_AUDIO_DISABLE": "0"]
        let negotiated: Set<String> = ["host-spectrum-v1"]
        XCTAssertTrue(SceneSpectrumDelivery.enabled(environment: consent, capabilities: negotiated))
        XCTAssertFalse(SceneSpectrumDelivery.enabled(environment: consent, capabilities: []))
        XCTAssertFalse(SceneSpectrumDelivery.enabled(environment: [:], capabilities: negotiated))
        for (key, value) in ["SCENE_AUDIO_LIVE": "0", "SCENE_AUDIO_DISABLE": "1",
                             "KEIRA_SCENE_PREPARE": "1", "KEIRA_SCENE_PREVIEW_SURFACE": "1",
                             "KEIRA_SCENE_RENDITION_PIXEL_WIDTH": "640"] {
            var disabled = consent
            disabled[key] = value
            XCTAssertFalse(SceneSpectrumDelivery.enabled(environment: disabled, capabilities: negotiated), key)
        }
    }

    func testSpectrumIsBoundedAndDeliveryPreservesControlPipe() async throws {
        XCTAssertNil(SceneSpectrumDelivery.packet([0]))
        var samples = [Float](repeating: 0, count: 128)
        samples[0] = .infinity
        samples[1] = .nan
        samples[2] = -1
        samples[63] = 0.5
        samples[64] = 2
        let data = try XCTUnwrap(SceneSpectrumDelivery.packet(samples))
        XCTAssertLessThan(data.count, 512)
        let pipe = Pipe()
        let handle = pipe.fileHandleForWriting
        // Darwin adds a write-history bit to F_GETFL on the first write.
        // Verify the two flags delivery actually modifies.
        let flags = fcntl(handle.fileDescriptor, F_GETFL) & O_NONBLOCK
        let sigpipe = fcntl(handle.fileDescriptor, F_GETNOSIGPIPE)
        XCTAssertTrue(SceneSpectrumDelivery.send(data, to: handle.fileDescriptor))
        XCTAssertEqual(fcntl(handle.fileDescriptor, F_GETFL) & O_NONBLOCK, flags)
        XCTAssertEqual(fcntl(handle.fileDescriptor, F_GETNOSIGPIPE), sigpipe)
        XCTAssertEqual(data.last, 10)
        let delivered = pipe.fileHandleForReading.readData(ofLength: data.count)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: delivered) as? [String: String])
        XCTAssertEqual(json["command"], "set-spectrum-v1")
        let bins = try XCTUnwrap(Data(base64Encoded: json["bins"] ?? ""))
        XCTAssertEqual(bins.count, 128)
        XCTAssertEqual(bins.prefix(3), Data([0, 0, 0]))
        XCTAssertEqual(bins[63], 128)
        XCTAssertEqual(bins[64], 255)
        let peaks = try XCTUnwrap(Data(base64Encoded: json["peaks"] ?? ""))
        XCTAssertEqual(peaks.count, 128)
        XCTAssertEqual(peaks[64], 51)
        XCTAssertEqual(peaks.filter { $0 != 0 }.count, 1)
        let quiet = try XCTUnwrap(SceneSpectrumDelivery.packet(Array(repeating: 0.5, count: 128)))
        XCTAssertNil((try JSONSerialization.jsonObject(with: quiet) as? [String: String])?["peaks"])
        XCTAssertFalse(SceneSpectrumDelivery.send(Data(count: 513), to: handle.fileDescriptor))
    }
}
