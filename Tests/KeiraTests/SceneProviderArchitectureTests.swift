// SPDX-License-Identifier: MIT
import Foundation
import XCTest
@testable import Keira

final class SceneProviderArchitectureTests: XCTestCase {
    private let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("KeiraRenderer")

    func testProviderHasIndependentIdentityAndHostProtocol() throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("KeiraRenderer.json"))
        let manifest = try JSONDecoder().decode(SceneRendererComponentManifest.self, from: data)
        XCTAssertTrue(manifest.isSupported)
        XCTAssertTrue(manifest.isNativeCandidate)
        let info = try XCTUnwrap(NSDictionary(contentsOf: directory.appendingPathComponent("Info.plist")))
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, manifest.componentIdentifier)
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, manifest.componentVersion)
        XCTAssertEqual(info["CFBundleExecutable"] as? String, "KeiraSceneRenderer")
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "Keira Scene Renderer")
        XCTAssertNil(info["NSMicrophoneUsageDescription"])
        XCTAssertNil(info["NSAppleEventsUsageDescription"])
    }

    func testNewManifestCannotMasqueradeAsExternalProvider() throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("KeiraRenderer.json"))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for (key, value) in [
            "license": "other", "implementation": "other", "schemaVersion": 1, "protocolVersion": 0,
            "providerRepository": "https://example.com/example", "patches": ["a.patch"],
            "componentIdentifier": "invalid", "componentVersion": "\n"
        ] as [String: Any] {
            var copy = fields
            copy[key] = value
            let candidate = try JSONSerialization.data(withJSONObject: copy)
            let manifest = try JSONDecoder().decode(SceneRendererComponentManifest.self, from: candidate)
            XCTAssertFalse(manifest.isSupported, key)
        }
    }
}
