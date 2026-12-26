import Foundation
import XCTest
@testable import Keira

private func workshopItem(_ id: String, type: String = "Web", rating: String = "Everyone",
                          updated: Int = 100) throws -> SteamWorkshopItem {
    let json = """
    {"response":{"publishedfiledetails":[{"result":1,"publishedfileid":"\(id)",
    "consumer_app_id":431960,"tags":[{"tag":"\(type)"},{"tag":"\(rating)"}],
    "file_size":"120","time_updated":\(updated)}]}}
    """
    return try SteamWorkshopAPIClient.decodeDetails(data: Data(json.utf8))
}

final class WorkshopSceneAssetsTests: XCTestCase {
    func testUsesOnlyTheWindowsAssetTree() throws {
        let args = try WorkshopDownload.Operation.assets("user").arguments(root: "/stage")
        XCTAssertEqual(args, ["-app", "431960", "-remember-password", "-username", "user", "-os", "windows",
                              "-filelist", "/stage/assets.txt", "-dir", "/stage/content", "-validate"])
        XCTAssertThrowsError(try WorkshopDownload.Operation.assets("-bad").arguments(root: "/stage"))
        let filter = String(WorkshopDownload.assetsFilter.dropFirst("regex:".count))
        for name in ["assets/materials/test.json", #"assets\shaders\fragment.frag"#,
                     "assets/materials/datasets/example.tex", "assets/datasets-extra/example.json"] {
            XCTAssertNotNil(name.range(of: filter, options: .regularExpression))
        }
        for name in ["bin/assets/data", "wallpaper32.exe", "assets-other/other", "projects/example",
                     "assets/datasets/depth.onnx", #"assets\datasets\segment.onnx"#,
                     "assets/DATASETS/subfolder/test", #"assets/datasets\model.onnx"#] {
            XCTAssertNil(name.range(of: filter, options: .regularExpression))
        }
    }

    func testOnlyValidatedFilesPublishAndExistingAssetsAreNeverReplaced() throws {
        try withTemporaryDirectory { root in
            let paths = KeiraFileSystemPaths(homeDirectory: root.resolvingSymlinksInPath())
            let download = WorkshopDownload(paths: paths)
            let assets = paths.homeDirectory.appendingPathComponent("content/assets")
            let fm = FileManager.default
            try writeUTF8("test", to: assets.appendingPathComponent("materials/test.json"))
            try writeUTF8("skip", to: assets.deletingLastPathComponent().appendingPathComponent("program.exe"))
            XCTAssertThrowsError(try download.commitSceneAssets(assets))
            try writeUTF8("test", to: assets.appendingPathComponent("shaders/include/test.frag"))
            let link = assets.appendingPathComponent("link")
            try fm.createSymbolicLink(at: link, withDestinationURL: root)
            XCTAssertThrowsError(try download.commitSceneAssets(assets))
            try fm.removeItem(at: link)
            try download.commitSceneAssets(assets)
            XCTAssertTrue(fm.fileExists(atPath: download.sharedAssets.appendingPathComponent("materials/test.json").path))
            XCTAssertFalse(fm.fileExists(atPath: download.sharedAssets.deletingLastPathComponent().appendingPathComponent("program.exe").path))
            try writeUTF8("new", to: assets.appendingPathComponent("materials/test.json"))
            try writeUTF8("new", to: assets.appendingPathComponent("shaders/test.frag"))
            XCTAssertThrowsError(try download.commitSceneAssets(assets))
            XCTAssertEqual(try String(contentsOf: download.sharedAssets.appendingPathComponent("materials/test.json"),
                                      encoding: .utf8), "test")
        }
    }
}

final class WorkshopPresetTests: XCTestCase {
    func testResolvesSingleBaseAndOnlyImportsDeclaredValues() throws {
        try withTemporaryDirectory { root in
            let paths = KeiraFileSystemPaths(homeDirectory: root.resolvingSymlinksInPath())
            let preset = paths.homeDirectory.appendingPathComponent("123")
            let base = paths.homeDirectory.appendingPathComponent("456")
            try writeJSON(["dependency": "456", "title": "Blue", "workshopid": "123", "contentrating": "Everyone",
                           "preset": ["speed": 3, "background": "files/test.png", "unknown": "something"]],
                          to: preset.appendingPathComponent("project.json"))
            try writeUTF8("data", to: preset.appendingPathComponent("files/test.png"))
            try writeUTF8("unrelated", to: preset.appendingPathComponent("index.html"))
            let plan = try XCTUnwrap(WorkshopPreset.inspect(preset, id: "123", kind: .web))
            XCTAssertEqual(plan.id, "456")
            XCTAssertTrue(plan.accepts(try workshopItem("456"), showsMatureContent: false))
            XCTAssertFalse(plan.accepts(try workshopItem("456", rating: "Mature"), showsMatureContent: false))
            XCTAssertFalse(plan.accepts(try workshopItem("456", type: "Scene"), showsMatureContent: false))
            XCTAssertFalse(plan.accepts(try workshopItem("456", type: "Application"), showsMatureContent: true))
            XCTAssertFalse(plan.accepts(try workshopItem("789"), showsMatureContent: true))
            try writeJSON(["file": "index.html", "type": "Web", "workshopid": "456", "contentrating": "Everyone",
                           "general": ["properties": ["speed": ["type": "slider", "value": 1],
                                                      "background": ["type": "file", "value": "original.png"]]]],
                          to: base.appendingPathComponent("project.json"))
            try writeUTF8("original", to: base.appendingPathComponent("index.html"))
            try plan.materialize()
            try WorkshopDownload(paths: paths).commit(preset, id: "123", kind: .web)
            let output = paths.importedWallpapersRoot.appendingPathComponent("123")
            let project = try ProjectParser().parse(directoryURL: output)
            XCTAssertEqual(project.workshopID, "123")
            XCTAssertEqual(project.title, "Blue")
            XCTAssertEqual(project.kind, .web)
            XCTAssertEqual(project.properties.count, 2)
            XCTAssertEqual(project.properties.first { $0.id == "speed" }?.value, .number(3))
            let image = try XCTUnwrap(project.properties.first { $0.id == "background" }?.value?.stringValue)
            XCTAssertEqual(try String(contentsOf: output.appendingPathComponent(image), encoding: .utf8), "data")
            let images = WorkshopPreset.imageOverrides(project.properties, in: output)
            XCTAssertEqual(images, ["background": .string(output.appendingPathComponent(image).path)])
            XCTAssertEqual(try String(contentsOf: XCTUnwrap(project.entryURL), encoding: .utf8), "original")
        }
    }

    func testPresetImageMappingRejectsLinksAndUnrelatedNames() throws {
        try withTemporaryDirectory { root in
            let folder = root.resolvingSymlinksInPath().appendingPathComponent("project")
            let name = "preset-\(UUID().uuidString).png"
            let image = folder.appendingPathComponent(name)
            let target = root.appendingPathComponent(name)
            try writeUTF8("private", to: target)
            try writeUTF8("local", to: folder.appendingPathComponent("image.png"))
            try FileManager.default.createSymbolicLink(at: image, withDestinationURL: target)
            let names = [name, "../\(name)", "image.png", target.path, "preset-file.png"]
            let properties = names.map { WallpaperProperty(id: $0, title: "", kind: .file, value: .string($0)) }
            XCTAssertTrue(WorkshopPreset.imageOverrides(properties, in: folder).isEmpty)
            try FileManager.default.removeItem(at: image)
            try FileManager.default.linkItem(at: target, to: image)
            XCTAssertTrue(WorkshopPreset.imageOverrides(properties, in: folder).isEmpty)
        }
    }

    func testRejectsSelfNestedMismatchedOrEscapingDependencies() throws {
        try withTemporaryDirectory { root in
            let preset = root.resolvingSymlinksInPath().appendingPathComponent("123")
            let base = root.resolvingSymlinksInPath().appendingPathComponent("456")
            for id in ["123", "../456", "-1", "04", "0"] {
                try writeJSON(["dependency": id, "preset": ["value": 1]], to: preset.appendingPathComponent("project.json"))
                XCTAssertThrowsError(try WorkshopPreset.inspect(preset, id: "123", kind: .web))
            }
            try writeJSON(["dependency": "456", "preset": ["image": "../file.png"]],
                          to: preset.appendingPathComponent("project.json"))
            let plan = try XCTUnwrap(WorkshopPreset.inspect(preset, id: "123", kind: .web))
            var manifest: [String: Any] = [
                "dependency": "123", "file": "index.html", "type": "web",
                "general": ["properties": ["image": ["type": "file", "value": "default.png"]]]
            ]
            try writeUTF8("original", to: base.appendingPathComponent("index.html"))
            try writeJSON(manifest, to: base.appendingPathComponent("project.json"))
            XCTAssertThrowsError(try plan.materialize())
            manifest["dependency"] = nil
            try writeJSON(manifest, to: base.appendingPathComponent("project.json"))
            try writeUTF8("outside", to: root.appendingPathComponent("file.png"))
            XCTAssertThrowsError(try plan.materialize())
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("file.png"), encoding: .utf8), "outside")
        }
    }
}

final class WorkshopUpdateTests: XCTestCase {
    @MainActor
    func testChecksManagedVersionsIncludingBaseAndIgnoresReplacementImports() async throws {
        try await withTemporaryDirectory { root in
            let paths = KeiraFileSystemPaths(homeDirectory: root.resolvingSymlinksInPath())
            let project = paths.homeDirectory.appendingPathComponent("123")
            try writeJSON(["type": "Web", "file": "index.html", "contentrating": "Everyone"],
                          to: project.appendingPathComponent("project.json"))
            try writeUTF8("data", to: project.appendingPathComponent("index.html"))
            let receipt = try XCTUnwrap(WorkshopReceipt(item: workshopItem("123"), dependency: workshopItem("456")))
            try WorkshopDownload(paths: paths).commit(project, id: "123", kind: .web, receipt: receipt)
            let local = paths.importedWallpapersRoot.appendingPathComponent("123")
            let installed = try ProjectParser().parse(directoryURL: local)
            let pending = try await WorkshopReceipt.updates(for: [installed], paths: paths, showsMatureContent: false) { ids in
                XCTAssertEqual(ids, ["123", "456"])
                return try [workshopItem("123"), workshopItem("456", updated: 101)]
            }
            XCTAssertEqual(pending, ["123"])
            let unchanged = try await WorkshopReceipt.updates(for: [installed], paths: paths, showsMatureContent: false) { _ in
                try [workshopItem("123"), workshopItem("456", rating: "Mature", updated: 101)]
            }
            XCTAssertTrue(unchanged.isEmpty)
            try FileManager.default.moveItem(at: local, to: project)
            try FileManager.default.copyItem(at: project, to: local)
            let replaced = try await WorkshopReceipt.updates(for: [installed], paths: paths, showsMatureContent: false) { _ in
                XCTFail("Manual replacement must not send any Workshop IDs")
                return []
            }
            XCTAssertTrue(replaced.isEmpty)
        }
    }
}
