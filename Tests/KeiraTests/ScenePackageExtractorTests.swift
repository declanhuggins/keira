import Foundation
import XCTest
@testable import Keira

final class ScenePackageExtractorTests: XCTestCase {
    func testExtractsNestedPKGV0001Entries() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        try makePackage([
            ("scene.json", Data("{\"ok\":true}".utf8)),
            ("materials/sky.bin", Data([1, 2, 3, 4])),
        ]).write(to: packageURL)

        let output = sandbox.appendingPathComponent("unpacked", isDirectory: true)
        let urls = try ScenePackageExtractor().extract(packageURL: packageURL, to: output)

        XCTAssertEqual(urls.count, 2)
        XCTAssertEqual(
            try Data(contentsOf: output.appendingPathComponent("scene.json")),
            Data("{\"ok\":true}".utf8)
        )
        XCTAssertEqual(
            try Data(contentsOf: output.appendingPathComponent("materials/sky.bin")),
            Data([1, 2, 3, 4])
        )
    }

    func testReadsOneValidatedEntryWithoutExtractingPackage() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        let scene = Data("{\"general\":{\"orthogonalprojection\":{\"width\":1920,\"height\":1080}}}".utf8)
        try makePackage([
            ("scene.json", scene),
            ("materials/unused.bin", Data([1, 2, 3])),
        ]).write(to: packageURL)

        XCTAssertEqual(
            try ScenePackageExtractor().data(forEntryNamed: "SCENE.JSON", in: packageURL),
            scene
        )
        XCTAssertNil(
            try ScenePackageExtractor().data(forEntryNamed: "missing.json", in: packageURL)
        )
    }

    func testRejectsParentTraversalBeforeWriting() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        try makePackage([("../escaped.txt", Data("no".utf8))]).write(to: packageURL)

        XCTAssertThrowsError(
            try ScenePackageExtractor().extract(
                packageURL: packageURL,
                to: sandbox.appendingPathComponent("output")
            )
        ) { error in
            XCTAssertEqual(error as? ScenePackageError, .unsafeEntryPath("../escaped.txt"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.appendingPathComponent("escaped.txt").path))
    }

    func testRejectsEntryWhosePayloadExceedsPackage() throws {
        var malformed = makePackage([("scene.json", Data("x".utf8))])
        malformed.removeLast()

        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        try malformed.write(to: packageURL)

        XCTAssertThrowsError(try ScenePackageExtractor().entries(in: packageURL))
    }

    func testRejectsCaseFoldedDuplicateEntriesBeforeWriting() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        try makePackage([
            ("scene.json", Data("first".utf8)),
            ("SCENE.JSON", Data("second".utf8)),
        ]).write(to: packageURL)

        XCTAssertThrowsError(
            try ScenePackageExtractor().extract(
                packageURL: packageURL,
                to: sandbox.appendingPathComponent("output")
            )
        ) { error in
            XCTAssertEqual(error as? ScenePackageError, .duplicateEntryPath("SCENE.JSON"))
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: sandbox.appendingPathComponent("output").path)
        )
    }

    func testOverwriteSwapsInTheNewExtraction() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        try makePackage([("scene.json", Data("new".utf8))]).write(to: packageURL)
        let destination = sandbox.appendingPathComponent("output", isDirectory: true)
        try writeUTF8("old", to: destination.appendingPathComponent("old.txt"))

        try ScenePackageExtractor().extract(
            packageURL: packageURL,
            to: destination,
            overwrite: true
        )

        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("scene.json"), encoding: .utf8),
            "new"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("old.txt").path))
    }

    func testRefusesExistingDestinationContainingASymlink() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        try makePackage([("materials/escape.txt", Data("blocked".utf8))]).write(to: packageURL)

        let outside = sandbox.appendingPathComponent("outside", isDirectory: true)
        let destination = sandbox.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: destination.appendingPathComponent("materials"),
            withDestinationURL: outside
        )

        XCTAssertThrowsError(
            try ScenePackageExtractor().extract(packageURL: packageURL, to: destination)
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: outside.appendingPathComponent("escape.txt").path)
        )
    }

    func testRejectsUnknownVersion() throws {
        var data = Data()
        appendString("PKGV9999", to: &data)
        appendUInt32(0, to: &data)

        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        try data.write(to: packageURL)

        XCTAssertThrowsError(try ScenePackageExtractor().entries(in: packageURL)) { error in
            XCTAssertEqual(error as? ScenePackageError, .unsupportedVersion("PKGV9999"))
        }
    }

    func testReadsRecentPackageTables() throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let packageURL = sandbox.appendingPathComponent("scene.pkg")
        for version in ["PKGV0023", "PKGV0024", "PKGV0025"] {
            var data = makePackage([("scene.json", Data("{}".utf8))])
            data.replaceSubrange(4..<12, with: Data(version.utf8))
            try data.write(to: packageURL)
            XCTAssertEqual(try ScenePackageExtractor().entries(in: packageURL).map(\.path), ["scene.json"])
        }
    }

    func testPackedEditorKeepsAssetsAndBindingsThroughSteamUpdateAndReopen() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("12345")
            let library = root.appendingPathComponent("Library")
            let manifest = source.appendingPathComponent("project.json")
            try writeJSON(["title":"Sunset", "type":"scene", "workshopid":"12345", "file":"sky.json",
                           "contentrating":"Questionable", "preview":"images/preview.jpg"], to: manifest)
            let photo = Data([15, 19, 20])
            try createDirectory(source.appendingPathComponent("images"))
            try photo.write(to: source.appendingPathComponent("images/preview.jpg"))
            let scene = Data(#"""
            {"general":{"orthogonalprojection":{"width":1920,"height":1080}},"objects":[
                {"id":17,"name":"Sky","image":"models/sky.json","origin":{"value":"720 500 -2","script":"preserve"},
                 "visible":{"value":true,"user":"show"},"effects":[{"file":"something.json"}]},
                {"id":18,"name":"Sky","parent":17,"origin":[1,2,4],"text":{"value":"Old","animation":"keep"}}
            ]}
            """#.utf8)
            let texture = Data([0, 1, 200, 2, 3])
            var data = makePackage([("sky.json", scene), ("materials/sky.tex", texture)])
            data.replaceSubrange(4..<12, with: Data("PKGV0024".utf8))
            let package = source.appendingPathComponent("sky.pkg")
            try data.write(to: package)
            try writeUTF8("subscription", to: source.appendingPathComponent(CompanionSyncClient.markerFileName))
            let original = try ProjectParser().parse(directoryURL: source)
            guard case .packed(let copy) = try EditorWallpaperImport.load(original) else { return XCTFail() }
            var edits = copy.scene.layers
            edits[0].move(by: CGSize(width: 40, height: 10), on: CGSize(width: 960, height: 540),
                          projection: copy.scene.size)
            edits[0].visible = false
            edits[1].text = "New"
            edits[1].origin = CGPoint(x: 5, y: -1)
            edits[1].alpha = 0.25
            edits[1].scale = CGPoint(x: -1.5, y: 1.25)
            let first = try copy.publish(edits, title: "Personal", into: library)
            XCTAssertTrue(first.canApply)
            XCTAssertNil(first.workshopID)
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: first.directoryURL.appendingPathComponent(CompanionSyncClient.markerFileName).path))
            XCTAssertEqual(first.contentRating, .questionable)
            XCTAssertEqual(try Data(contentsOf: package), data)
            XCTAssertEqual(try ProjectParser().parse(directoryURL: source), original)
            // An update replaces the original, then an unsubscribe removes its folder.
            try Data("updated".utf8).write(to: package)
            try FileManager.default.removeItem(at: source)
            let next = try copy.publish(edits, title: "Personal", into: library)
            XCTAssertNotEqual(first.id, next.id)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(next.previewURL)), photo)
            let reader = ScenePackageExtractor()
            let output = try XCTUnwrap(next.scenePackageURL)
            XCTAssertEqual(try reader.data(forEntryNamed: "materials/sky.tex", in: output), texture)
            let json = try XCTUnwrap(reader.data(forEntryNamed: "sky.json", in: output))
            let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String:Any])
            let layers = try XCTUnwrap(dict["objects"] as? [[String:Any]])
            XCTAssertEqual((layers[0]["origin"] as? [String:String])?["script"], "preserve")
            XCTAssertEqual((layers[0]["visible"] as? [String:Any])?["user"] as? String, "show")
            XCTAssertEqual((layers[0]["effects"] as? [[String:String]])?.first?["file"], "something.json")
            XCTAssertEqual((layers[1]["origin"] as? [Double]), [5,-1,4])
            XCTAssertEqual((layers[1]["text"] as? [String:String])?["animation"], "keep")
            XCTAssertEqual(edits[0].origin, CGPoint(x: 800, y: 480))
            let reopened = try EditorSceneCopy(next)
            XCTAssertEqual(reopened.scene.layers, edits)
            let third = try reopened.publish(edits, title: "Again", into: library)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(third.scenePackageURL)).count, try Data(contentsOf: output).count)
            let items = LibraryScanner().scan(workshopContentDirectories: [], customRoots: [library], bundledProjectDirectory: nil)
            XCTAssertEqual(Set(items.projects.map(\.id)), [first.id, next.id, third.id])
        }
    }

    func testPackedEditorRejectsUnsafeAndAmbiguousSources() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let folder = root.appendingPathComponent("12345")
            try writeJSON(["type":"scene","file":"scene.json"], to: folder.appendingPathComponent("project.json"))
            let scene = Data(#"{"general":{"orthogonalprojection":{"width":600,"height":300}},"objects":[{"name":"A"}]}"#.utf8)
            let package = folder.appendingPathComponent("scene.pkg")
            let project = try ProjectParser().parse(directoryURL: folder)
            for name in ["../unsafe", "SCENE.JSON", "/absolute", "a\\..\\b"] {
                try makePackage([("scene.json", scene), (name, scene)]).write(to: package)
                XCTAssertThrowsError(try EditorSceneCopy(project))
            }
            try makePackage([("scene.json", scene)]).write(to: package)
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("materials"), withDestinationURL: root)
            XCTAssertThrowsError(try EditorSceneCopy(project))
        }
    }


    private func makePackage(_ files: [(String, Data)]) -> Data {
        var data = Data()
        appendString("PKGV0001", to: &data)
        appendUInt32(UInt32(files.count), to: &data)

        var relativeOffset: UInt32 = 0
        for (path, payload) in files {
            appendString(path, to: &data)
            appendUInt32(relativeOffset, to: &data)
            appendUInt32(UInt32(payload.count), to: &data)
            relativeOffset += UInt32(payload.count)
        }
        for (_, payload) in files {
            data.append(payload)
        }
        return data
    }

    private func appendString(_ value: String, to data: inout Data) {
        let bytes = Data(value.utf8)
        appendUInt32(UInt32(bytes.count), to: &data)
        data.append(bytes)
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    private func makeSandbox() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeiraScenePackageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
