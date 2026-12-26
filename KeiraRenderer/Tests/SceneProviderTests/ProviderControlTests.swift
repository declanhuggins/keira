// SPDX-License-Identifier: MIT
import AppKit
import Metal
import XCTest
@testable import KeiraSceneProvider

final class ProviderControlTests: XCTestCase {
    @MainActor
    func testDesktopWindowIsFullSizeBeforeFirstPresentation() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: 17, y: 11, width: 640, height: 360)
        let layer = CAMetalLayer()
        let window = Playback.makeDesktopWindow(frame: frame, layer: layer)
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.animationBehavior, .none)
        XCTAssertEqual(window.frame, frame)
        XCTAssertEqual(view.bounds, CGRect(origin: .zero, size: frame.size))
        XCTAssertEqual(layer.frame, view.bounds)
        XCTAssertTrue(layer.animationKeys()?.isEmpty ?? true)
    }

    func testDisplayIntervalsPreserveLowFrameRatesAndBoundWakeGaps() {
        XCTAssertEqual(SceneFrameClock.elapsed(previous: 92, sample: 92.1), 0.1, accuracy: 1e-9)
        XCTAssertEqual(SceneFrameClock.elapsed(previous: 92, sample: 92), 0)
        XCTAssertEqual(SceneFrameClock.elapsed(previous: 92, sample: 0), 0)
        XCTAssertEqual(SceneFrameClock.elapsed(previous: 92, sample: 105), 0.25)
    }

    func testResumeAndGraphChangePreserveTheFirstPresentationInterval() {
        var clock = SceneFrameClock()
        clock.start(at: 0)
        clock.advance(to: 0.03, rate: 1)
        clock.start(at: 0.05)
        // One missed display tick, followed by a stale callback.
        clock.advance(to: 0.09, rate: 1)
        clock.advance(to: 0.06, rate: 1)
        clock.advance(to: 0.12, rate: 1)
        XCTAssertEqual(clock.seconds, 0.12, accuracy: 1e-9)
        clock.suspend()
        clock.advance(to: 99, rate: 1)
        clock.start(at: 100)
        clock.advance(to: 100.03, rate: 2)
        XCTAssertEqual(clock.seconds, 0.18, accuracy: 1e-9)
        clock = SceneFrameClock()
        clock.start(at: 102)
        clock.advance(to: 102.03, rate: 1)
        XCTAssertEqual(clock.seconds, 0.03, accuracy: 1e-9)
    }

    func testDesktopQueueBoundsUnfinishedSubmissionsAndRecoversOnCompletion() throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue(),
              let gate = gpu.makeSharedEvent() else { throw XCTSkip("Requires Metal shared events") }
        let frames = DesktopFrameQueue()
        let first = try XCTUnwrap(queue.makeCommandBuffer())
        let second = try XCTUnwrap(queue.makeCommandBuffer())
        let third = try XCTUnwrap(queue.makeCommandBuffer())
        first.encodeWaitForEvent(gate, value: 1)
        defer { gate.signaledValue = 1 }
        try frames.submit(first)
        XCTAssertTrue(try frames.available())
        try frames.submit(second)
        XCTAssertFalse(try frames.available())
        XCTAssertThrowsError(try frames.submit(third))
        XCTAssertEqual(third.status, .notEnqueued)
        gate.signaledValue = 1
        second.waitUntilCompleted()
        XCTAssertTrue(try frames.available())
        try frames.submit(third)
        third.waitUntilCompleted()
        XCTAssertEqual(third.status, .completed)
        XCTAssertTrue(try frames.available())
    }

    private func environment(_ root: URL) -> [String: String] {
        ["SCENE_GUI_PROJECT": root.path + "/project.json", "KEIRA_SCENE_PROVIDER": "1",
         "KEIRA_SCENE_PROTOCOL_VERSION": "1", "KEIRA_SCENE_STATUS_TOKEN": UUID().uuidString,
         "KEIRA_SCENE_STATUS_FILE": root.path + "/status-\(UUID().uuidString).json",
         "KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH": root.path + "/.scene-first-frame-\(UUID().uuidString).png"]
    }

    func testConsentAndSafeSwitchBoundaries() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let env = environment(root)
        let initial = try Launch(env)
        let channel = try HostChannel(env)
        XCTAssertFalse(initial.scripts)
        XCTAssertFalse(initial.audioResponse)
        XCTAssertTrue(initial.muted)
        let request = UUID().uuidString
        let url = root.appendingPathComponent(".scene-first-frame-\(UUID().uuidString).png")
        func change(_ path: String, _ dest: String, _ token: String) throws -> Launch {
            try ProjectChange(projectManifestPath: path, requestToken: token,
                              properties: ["color":"1 0 0"], muted: false, outputScalingMode: 2,
                              presentation: nil, nativeWallpaperSession: nil, fallbackSnapshotPath: dest)
                .validate(current: initial, channel: channel).0
        }
        XCTAssertThrowsError(try change("/tmp/../project.json", url.path, request))
        XCTAssertThrowsError(try change("/tmp/project.json", "/tmp/" + url.lastPathComponent, request))
        XCTAssertThrowsError(try change("/tmp/project.json", channel.poster!.path, request))
        XCTAssertThrowsError(try change("/tmp/project.json", url.path, "bad"))
        let new = try change("/tmp/project.json", url.path, request)
        XCTAssertEqual(new.properties["color"], "1 0 0")
        XCTAssertFalse(new.scripts)
        XCTAssertFalse(new.audioResponse)
        XCTAssertFalse(new.muted)
        XCTAssertTrue(initial.muted)
        XCTAssertThrowsError(try PropertyUpdate.validate(["bad\0name": "value"]))
    }

    func testRenderBudgetHasHysteresisAndRespectsFixedScale() throws {
        var env = ["SCENE_GUI_PROJECT": "/tmp/project.json", "KEIRA_SCENE_DYNAMIC_RESOLUTION": "1"]
        var budget = try RenderBudget(config: Launch(env))
        XCTAssertTrue(budget.measuresGPU)
        for _ in 0..<7 { budget.observe(0.1) }
        XCTAssertEqual(budget.scale, 1)
        budget.observe(0.1)
        XCTAssertEqual(budget.scale, 0.875)
        for _ in 0..<89 { budget.observe(0.002) }
        XCTAssertEqual(budget.scale, 0.875)
        budget.observe(0.002)
        XCTAssertEqual(budget.scale, 1)
        for _ in 0..<120 { budget.observe(1) }
        XCTAssertEqual(budget.scale, 0.5)
        env["KEIRA_SCENE_METALFX"] = "1"
        env["KEIRA_SCENE_METALFX_SCALE"] = "0.67"
        var fixed = try RenderBudget(config: Launch(env))
        XCTAssertFalse(fixed.measuresGPU)
        for _ in 0..<128 { fixed.observe(1) }
        XCTAssertEqual(fixed.scale, 0.67)
    }

    func testNativeSessionIsBoundToExactRequestAndDisplay() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let entry = UUID().uuidString
        let display = UUID()
        let token = UUID().uuidString + UUID().uuidString
        let dir = root.appendingPathComponent(entry, isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        let request = dir.appendingPathComponent("scene-request-\(display.uuidString).json")
        let output = dir.appendingPathComponent("scene-session-\(display.uuidString).json")
        func session() throws -> NativeSession {
            try NativeSession(entry: entry, path: output.path, token: token, display: display, root: root)
        }
        func issue(_ nonce: String) throws {
            try JSONSerialization.data(withJSONObject: ["schemaVersion":1, "sessionToken":nonce])
                .write(to: request, options: .atomic)
        }
        XCTAssertThrowsError(try session())
        try issue(token)
        let valid = try session()
        XCTAssertThrowsError(try NativeSession(entry: entry, path: output.path, token: token, display: nil, root: root))
        try issue("replaced")
        XCTAssertThrowsError(try valid.publish(surfaceID: 1))
        XCTAssertFalse(fileManager.fileExists(atPath: output.path))
        try issue(token)
        XCTAssertThrowsError(try valid.publish(surfaceID: 0))
        try valid.publish(surfaceID: 42)
        XCTAssertThrowsError(try valid.publish(surfaceID: 43))
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
        XCTAssertEqual(result["sessionToken"] as? String, token)
        XCTAssertEqual(result["surfaceID"] as? UInt32, 42)
        XCTAssertEqual(result["providerPID"] as? Int32, getpid())
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "providerPID": Int32.max,
                                                      "sessionToken": "another-session"])
            .write(to: output, options: .atomic)
        XCTAssertThrowsError(try valid.publish(surfaceID: 44))
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "providerPID": Int32.max,
                                                      "sessionToken": token])
            .write(to: output, options: .atomic)
        try valid.publish(surfaceID: 45)
        try fileManager.removeItem(at: output)
        try fileManager.createSymbolicLink(at: output, withDestinationURL: request)
        XCTAssertThrowsError(try valid.publish(surfaceID: 44))
        try fileManager.removeItem(at: request)
        try fileManager.createSymbolicLink(at: request, withDestinationURL: output)
        XCTAssertThrowsError(try session())
    }
}
