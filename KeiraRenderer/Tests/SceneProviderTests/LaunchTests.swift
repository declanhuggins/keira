// SPDX-License-Identifier: MIT
import XCTest
@testable import KeiraSceneProvider

final class LaunchTests: XCTestCase {
    func testSamplingSettingsAreIndependentOfRenderResolution() throws {
        var env = ["SCENE_GUI_PROJECT": "/tmp/project.json"]
        XCTAssertEqual(try Launch(env).sampling, .standard)
        env["KEIRA_SCENE_QUALITY"] = "ultra"
        env["KEIRA_SCENE_TEXTURE_MAX_DIMENSION"] = "2048"
        env["KEIRA_SCENE_MSAA"] = "4"
        let launch = try Launch(env)
        XCTAssertEqual(launch.sampling.tier, .ultra)
        XCTAssertEqual(launch.sampling.maximumDimension, 2048)
        XCTAssertEqual(launch.sampling.samples, 4)
        XCTAssertEqual(launch.resolution, 1)
        for key in ["KEIRA_SCENE_QUALITY", "KEIRA_SCENE_TEXTURE_MAX_DIMENSION", "KEIRA_SCENE_MSAA"] {
            var invalid = env
            invalid[key] = "3"
            XCTAssertThrowsError(try Launch(invalid))
        }
    }

    func testRequiresBoundedHostInputs() throws {
        let base = ["SCENE_GUI_PROJECT": "/tmp/project.json"]
        XCTAssertFalse(try Launch(base).interaction)
        XCTAssertThrowsError(try Launch([:]))
        for (key, value) in [
            "SCENE_GUI_PROJECT": "../project.json", "SCENE_GUI_MAX_FPS": "241",
            "KEIRA_SCENE_PREVIEW_SURFACE": "1", "KEIRA_SCENE_RENDITION_PIXEL_WIDTH": "8193",
            "KEIRA_SCENE_PRESENTATION_RATE": "nan", "KEIRA_NATIVE_WALLPAPER_SESSION_PATH": "/tmp/session",
            "SCENE_USER_PROPERTY_test": String(repeating: "x", count: 16385)
        ] {
            var document = base
            document[key] = value
            XCTAssertThrowsError(try Launch(document), key)
        }
    }

    func testFramingUsesWholeViewportAndIgnoresPanWhenNotFree() throws {
        var options = ["SCENE_GUI_PROJECT": "/tmp/project.json", "KEIRA_SCENE_PRESENTATION_FREE": "1",
                       "KEIRA_SCENE_PRESENTATION_X": "0.25", "KEIRA_SCENE_PRESENTATION_Y": "-0.2",
                       "KEIRA_SCENE_PRESENTATION_ZOOM": "2", "KEIRA_SCENE_PRESENTATION_FLIP_X": "1"]
        let size = CGSize(width: 100, height: 80)
        let transform = try Launch(options).transform(in: size)
        XCTAssertEqual(CGPoint(x: 50, y: 40).applying(transform), CGPoint(x: 75, y: 24))
        options["KEIRA_SCENE_PRESENTATION_FREE"] = "0"
        let mirrored = try Launch(options).transform(in: size)
        XCTAssertEqual(CGPoint(x: 10, y: 20).applying(mirrored), CGPoint(x: 90, y: 20))
    }

    func testOnlyHostGeneratedOutputNamesAllowed() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let name = "status-\(UUID().uuidString).json"
        var env = ["KEIRA_SCENE_PROVIDER": "1", "KEIRA_SCENE_PROTOCOL_VERSION": "1",
                   "KEIRA_SCENE_STATUS_TOKEN": UUID().uuidString, "KEIRA_SCENE_STATUS_FILE": directory.path + "/" + name]
        let channel = try HostChannel(env)
        try channel.respond()
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: channel.receipt)) as? [String: Any]
        XCTAssertEqual(json?["token"] as? String, channel.token)
        try manager.createSymbolicLink(at: directory.appendingPathComponent("link"), withDestinationURL: directory)
        for path in ["link/" + name, "../" + name, "status-invalid.json", "settings.json"] {
            env["KEIRA_SCENE_STATUS_FILE"] = directory.path + "/" + path
            XCTAssertThrowsError(try HostChannel(env), path)
        }
    }

    func testDiscardMalformedFramesAndResume() {
        var decoder = CommandFramer()
        var lines = [String]()
        for block in [Data("fi".utf8), Data("rst\n".utf8), Data(repeating: 65, count: 1_048_577), Data("tail\nsecond\n".utf8)] {
            decoder.accept(block) { lines.append(String(decoding: $0, as: UTF8.self)) }
        }
        XCTAssertEqual(lines, ["first", "second"])
    }
}
