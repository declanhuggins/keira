import Foundation
import XCTest
@testable import Keira

final class WallpaperPresetTests: XCTestCase {
    func testCaptureRestoresEffectiveValuesAndSkipsIncompatibleOrLocalFileControls() {
        let enabled = WallpaperProperty(id: "enabled", title: "Enabled", kind: .bool, value: .bool(true))
        let color = WallpaperProperty(id: "color", title: "Color", kind: .color, value: .string("1 1 1"))
        let photo = WallpaperProperty(id: "photo", title: "Photo", kind: .file)
        let changed = WallpaperProperty(id: "changed", title: "Changed", kind: .text, value: .string("old"))
        let speed = WallpaperProperty(
            id: "speed", title: "Speed", kind: .slider, value: .number(100), minimum: 0, maximum: 100
        )
        let mode = WallpaperProperty(
            id: "mode", title: "Mode", kind: .combo, value: .string("old"),
            options: [.init(label: "Old", value: .string("old"))]
        )
        let preset = WallpaperPreset.capture(
            named: "Morning",
            presentation: .init(audioVolume: 0.3, zoom: 1.25),
            definitions: [enabled, color, photo, changed, speed, mode],
            overrides: ["color": .string("0.5 0.7 0.8"), "photo": .string("old.jpg")]
        )
        XCTAssertNil(preset.properties["photo"])
        XCTAssertEqual(preset.presentation.audioVolume, 0.3)

        let changedType = WallpaperProperty(id: "changed", title: "Changed", kind: .texture)
        let newSpeed = WallpaperProperty(
            id: "speed", title: "Speed", kind: .slider, value: .number(1), minimum: 0, maximum: 10
        )
        let newMode = WallpaperProperty(
            id: "mode", title: "Mode", kind: .combo, value: .string("new"),
            options: [.init(label: "New", value: .string("new"))]
        )
        let newDefinitions = [enabled, color, photo, changedType, newSpeed, newMode]
        let result = preset.applyingProperties(to: newDefinitions, currentOverrides: [
            "enabled": .bool(false), "photo": .string("current.jpg"), "changed": .string("current.png"),
            "speed": .number(3), "mode": .string("new"),
        ])
        XCTAssertEqual(result, [
            "color": .string("0.5 0.7 0.8"), "enabled": .bool(true), "photo": .string("current.jpg"),
            "changed": .string("current.png"), "speed": .number(3), "mode": .string("new"),
        ])
    }

    func testPersistenceBoundsAndPreservesUnsupportedDocuments() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("presets.json")
            let persistence = WallpaperPresetPersistence(fileURL: file)
            XCTAssertEqual(try persistence.load(), [:])

            let future = Data(#"{"schemaVersion":2,"presets":{"new":[]}}"#.utf8)
            try future.write(to: file)
            XCTAssertThrowsError(try persistence.load())
            XCTAssertThrowsError(try persistence.save([:]))
            XCTAssertEqual(try Data(contentsOf: file), future)

            try Data(repeating: 0, count: 4 * 1024 * 1024 + 1).write(to: file)
            XCTAssertThrowsError(try persistence.load())
            XCTAssertThrowsError(try persistence.save([:]))
        }
    }

    func testPersistenceRejectsSymbolicLinksAndDuplicateNames() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("presets.json")
            let target = directory.appendingPathComponent("target.json")
            let persistence = WallpaperPresetPersistence(fileURL: file)
            let normal = WallpaperPreset.capture(named: "Day", presentation: .default, definitions: [], overrides: [:])
            let duplicate = WallpaperPreset.capture(named: "day", presentation: .default, definitions: [], overrides: [:])
            XCTAssertThrowsError(try persistence.save(["project": [normal, duplicate]]))

            try WallpaperPresetPersistence(fileURL: target).save(["project": [normal]])
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
            XCTAssertThrowsError(try persistence.load())
            XCTAssertThrowsError(try persistence.save([:]))
            XCTAssertEqual(try WallpaperPresetPersistence(fileURL: target).load(), ["project": [normal]])
        }
    }

    func testPersistenceKeepsSameNamedVariantsSeparateByWallpaper() throws {
        try withTemporaryDirectory { directory in
            let persistence = WallpaperPresetPersistence(fileURL: directory.appendingPathComponent("nested/presets.json"))
            let control = WallpaperProperty(id: "enabled", title: "Enabled", kind: .bool, value: .bool(true))
            let first = WallpaperPreset.capture(
                named: "Night", presentation: .init(audioVolume: 0.3), definitions: [control],
                overrides: ["enabled": .bool(false)]
            )
            let second = WallpaperPreset.capture(
                named: "Night", presentation: .default, definitions: [control], overrides: [:]
            )
            try persistence.save(["first": [first], "second": [second]])
            XCTAssertEqual(try persistence.load(), ["first": [first], "second": [second]])
            XCTAssertEqual(first.applyingProperties(to: [control], currentOverrides: [:]), ["enabled": .bool(false)])
            XCTAssertEqual(second.applyingProperties(to: [control], currentOverrides: [:]), [:])

            try persistence.save(["second": [second]])
            XCTAssertEqual(try persistence.load(), ["second": [second]])
        }
    }

    func testExchangeUsesWorkshopIdentityAcrossLibraryLocationsAndMakesALocalCopy() throws {
        try withTemporaryDirectory { directory in
            let oldRoot = directory.appendingPathComponent("old-private-location")
            let newRoot = directory.appendingPathComponent("new-library")
            let source = project(at: oldRoot, workshopID: "123")
            let target = project(at: newRoot, workshopID: "123")
            let control = WallpaperProperty(id: "color", title: "Color", kind: .color, value: .string("1 1 1"))
            let localFile = WallpaperProperty(id: "photo", title: "Photo", kind: .file)
            let preset = WallpaperPreset.capture(
                named: "Sunset", presentation: .init(zoom: 1.25), definitions: [control, localFile],
                overrides: ["color": .string("0.5 0.4 0.3"), "photo": .string("/private/photo.jpg")]
            )
            let transfer = directory.appendingPathComponent("transfer.json")
            try WallpaperPresetExchange.write(preset, for: source, to: transfer)

            let json = try String(contentsOf: transfer, encoding: .utf8)
            XCTAssertFalse(json.contains("old-private-location"))
            XCTAssertFalse(json.contains("photo.jpg"))

            let imported = try WallpaperPresetExchange.read(from: transfer, for: target)
            XCTAssertNotEqual(imported.id, preset.id)
            XCTAssertEqual(imported.name, preset.name)
            XCTAssertEqual(imported.presentation, preset.presentation)
            XCTAssertEqual(imported.properties, preset.properties)
            XCTAssertEqual(
                imported.applyingProperties(to: [control, localFile], currentOverrides: ["photo": .string("kept.jpg")]),
                ["color": .string("0.5 0.4 0.3"), "photo": .string("kept.jpg")]
            )
            XCTAssertThrowsError(try WallpaperPresetExchange.read(from: transfer, for: project(at: newRoot, workshopID: "456")))
            XCTAssertThrowsError(try WallpaperPresetExchange.read(from: transfer, for: project(at: newRoot, kind: .video, workshopID: "123")))
        }
    }

    func testExchangeRejectsUnsafeFilesAndUnsupportedPayloads() throws {
        try withTemporaryDirectory { directory in
            let localProject = project(at: directory, workshopID: nil)
            let transfer = directory.appendingPathComponent("transfer.json")
            let link = directory.appendingPathComponent("link.json")
            let preset = WallpaperPreset.capture(named: "Day", presentation: .default, definitions: [], overrides: [:])
            try WallpaperPresetExchange.write(preset, for: localProject, to: transfer)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: transfer)
            XCTAssertThrowsError(try WallpaperPresetExchange.read(from: link, for: localProject))
            XCTAssertThrowsError(try WallpaperPresetExchange.read(from: directory, for: localProject))

            let bytes = try Data(contentsOf: transfer)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            json["version"] = 2
            try JSONSerialization.data(withJSONObject: json).write(to: transfer)
            XCTAssertThrowsError(try WallpaperPresetExchange.read(from: transfer, for: localProject))

            json["version"] = 1
            var presetJSON = try XCTUnwrap(json["preset"] as? [String: Any])
            presetJSON["properties"] = ["photo": ["kind": "file", "value": "/tmp/sample.jpg"]]
            json["preset"] = presetJSON
            try JSONSerialization.data(withJSONObject: json).write(to: transfer)
            XCTAssertThrowsError(try WallpaperPresetExchange.read(from: transfer, for: localProject))

            try Data(repeating: 0, count: WallpaperPresetExchange.maximumByteCount + 1).write(to: transfer)
            XCTAssertThrowsError(try WallpaperPresetExchange.read(from: transfer, for: localProject))
        }
    }

    func testImportedNamesPreserveExistingPresetsAndLengthLimit() {
        let name = String(repeating: "a", count: WallpaperPreset.maximumNameLength)
        let existing = WallpaperPreset.capture(named: name.uppercased(), presentation: .default, definitions: [], overrides: [:])
        let importedName = WallpaperPreset.importedName(name, among: [existing])
        XCTAssertTrue(importedName.hasSuffix(" (2)"))
        XCTAssertEqual(importedName.count, WallpaperPreset.maximumNameLength)
        XCTAssertEqual(WallpaperPreset.validatedName(importedName), importedName)
        let copy = WallpaperPreset.capture(named: importedName, presentation: .default, definitions: [], overrides: [:])
        XCTAssertTrue(WallpaperPreset.importedName(name, among: [existing, copy]).hasSuffix(" (3)"))
    }

    private func project(at directory: URL, kind: WallpaperKind = .scene, workshopID: String?) -> WallpaperProject {
        WallpaperProject(
            id: workshopID ?? directory.path, directoryURL: directory, title: "Fixture", kind: kind, workshopID: workshopID
        )
    }
}
