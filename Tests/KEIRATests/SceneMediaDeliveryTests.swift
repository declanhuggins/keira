// SPDX-License-Identifier: MIT
import XCTest
@testable import KEIRA

@MainActor
final class SceneMediaDeliveryTests: XCTestCase {
    func testSeparateSceneConsentPersistsAndClearsOnLock() async throws {
        let name = "SceneMedia-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = UserSettings(defaults: defaults)
        settings.allowsWebMediaIntegration = true
        settings.allowsSceneScripts = true
        settings.allowsSceneAudioResponse = true
        XCTAssertFalse(UserSettings(defaults: defaults).allowsSceneMediaIntegration)
        settings.allowsSceneMediaIntegration = true
        XCTAssertTrue(UserSettings(defaults: defaults).allowsSceneMediaIntegration)
        let manager = SceneRuntimeManager()
        let controller = SceneRuntimeCoordinator(primary: manager)
        XCTAssertFalse(manager.allowsMediaIntegration)
        controller.setMediaSharing(true)
        XCTAssertTrue(manager.allowsMediaIntegration)
        controller.applyPlaybackPolicy(summaryAction: .play, defaultAction: .play, displayActions: [:], isScreenLocked: true)
        XCTAssertFalse(manager.allowsMediaIntegration)
        controller.setMediaSharing(false)
        controller.applyPlaybackPolicy(summaryAction: .play, defaultAction: .play, displayActions: [:])
        XCTAssertFalse(manager.allowsMediaIntegration)
    }

    func testRequiresDesktopConsentScriptsAndBundledSubscriber() async {
        let root = URL(fileURLWithPath: "/Scene-\(UUID().uuidString).app")
        let binary = root.appendingPathComponent("Contents/Helpers/KEIRASceneRenderer.app/Contents/MacOS/KEIRASceneRenderer")
        let desktop = ["SCENE_JS_RUNTIME": "1"]
        let subscribed: Set<String> = ["host-media-v1"]
        func accepts(_ environment: [String: String], consent: Bool = true,
                     capabilities: Set<String>? = nil, url: URL? = nil) -> Bool {
            SceneMediaDelivery.enabled(consent: consent, environment: environment,
                                       capabilities: capabilities ?? subscribed, executable: url ?? binary, host: root)
        }
        XCTAssertTrue(accepts(desktop))
        XCTAssertFalse(accepts(desktop, consent: false))
        XCTAssertFalse(accepts(desktop, capabilities: ["host-spectrum-v1"]))
        XCTAssertFalse(accepts(desktop, url: binary.appendingPathExtension("other")))
        for (key, value) in ["SCENE_JS_RUNTIME": "0", "KEIRA_SCENE_PREPARE": "1",
                             "KEIRA_SCENE_PREVIEW_SURFACE": "1", "KEIRA_SCENE_RENDITION_PIXEL_WIDTH": "640"] {
            var env = desktop
            env[key] = value
            XCTAssertFalse(accepts(env), key)
        }
    }

    func testAtomicMetadataPacketHasOnlyLabelsAndTransport() async throws {
        let untrusted = String(repeating: "🎧\\\"\n", count: 320)
        var item = WebMediaIntegrationSnapshot()
        item.title = untrusted
        item.artist = untrusted
        item.albumTitle = untrusted
        item.albumArtist = untrusted
        item.thumbnailDataURL = "private"
        item.duration = 12.9
        item.position = 20
        item.playbackState = .playing
        let packet = SceneMediaDelivery.packet(item)
        XCTAssertLessThanOrEqual(packet.count, 512)
        XCTAssertEqual(packet.last, 0x0A)
        XCTAssertFalse(packet.dropLast().contains(0x0A))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: packet) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["command", "track"])
        XCTAssertEqual(body["command"] as? String, "set-media-v1")
        let track = try XCTUnwrap(body["track"] as? [String: Any])
        XCTAssertEqual(Set(track.keys), ["title", "artist", "albumTitle", "albumArtist", "state", "duration", "position"])
        XCTAssertEqual(track["position"] as? Double, 12)
        XCTAssertEqual(track["state"] as? Int, 1)
        let title = try XCTUnwrap(track["title"] as? String)
        XCTAssertTrue(title.hasPrefix("🎧"))
        XCTAssertFalse(title.contains("�"))
        XCTAssertFalse(title.contains("\n"))
        item.playbackState = .stopped
        let stop = try XCTUnwrap(JSONSerialization.jsonObject(with: SceneMediaDelivery.packet(item)) as? [String: Any])
        let cleared = try XCTUnwrap(stop["track"] as? [String: Any])
        XCTAssertEqual(cleared["title"] as? String, "")
        XCTAssertEqual(cleared["duration"] as? Int, 0)
        XCTAssertEqual(SceneMediaDelivery.packet(.disabled), SceneMediaDelivery.clear)
    }

    func testRevocationDuringPollDoesNotSendLateTrack() async throws {
        let (pending, started) = AsyncStream<Void>.makeStream()
        let (response, writer) = AsyncStream<WebMediaIntegrationSnapshot>.makeStream()
        let pipe = Pipe()
        let delivery = SceneMediaDelivery()
        delivery.start(pipe: pipe.fileHandleForWriting) {
            started.yield()
            for await track in response { return track }
            return .stopped
        }
        for await _ in pending { break }
        delivery.stop()
        writer.yield(WebMediaIntegrationSnapshot(title: "Late", playbackState: .playing))
        writer.finish()
        await Task.yield()
        try pipe.fileHandleForWriting.close()
        XCTAssertEqual(try pipe.fileHandleForReading.readToEnd(), SceneMediaDelivery.clear)
    }
}
