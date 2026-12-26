import AppKit
import ImageIO
import XCTest
@testable import Keira

@MainActor
final class WallpaperSharingTests: XCTestCase {
    private let fm = FileManager.default

    func testExportOptionsOnlyOfferSceneToolsForOneScene() {
        let root = FileManager.default.temporaryDirectory
        let scene = WallpaperProject(id: "scene", directoryURL: root, title: "Scene", kind: .scene)
        let video = WallpaperProject(id: "video", directoryURL: root, title: "Video", kind: .video)
        let secondScene = WallpaperProject(id: "other", directoryURL: root, title: "Other", kind: .scene)
        XCTAssertNil(WallpaperExportOptions([]))
        XCTAssertEqual(WallpaperExportOptions([scene]), .scene(scene))
        XCTAssertEqual(WallpaperExportOptions([video]), .file)
        XCTAssertEqual(WallpaperExportOptions([scene, video]), .files)
        XCTAssertEqual(WallpaperExportOptions([video, scene]), .files)
        XCTAssertEqual(WallpaperExportOptions([scene, secondScene]), .files)
    }

    private func png() throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        memset(try XCTUnwrap(rep.bitmapData), 255, rep.bytesPerRow * rep.pixelsHigh)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func command(_ path: String, _ args: [String], cwd: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.currentDirectoryURL = cwd
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private func verifyFrame(_ project: WallpaperProject, paths: KeiraFileSystemPaths) async throws {
        var configuration: SceneMobileRenditionConfiguration?
        if project.kind == .scene {
            // Opt in with the isolated helper built by build_scene_renderer.sh.
            guard let runtime = ProcessInfo.processInfo.environment["KEIRA_SHARING_TEST_RENDERER"] else { return }
            let assets = paths.homeDirectory.appendingPathComponent("assets")
            try createDirectory(assets.appendingPathComponent("materials"))
            try createDirectory(assets.appendingPathComponent("shaders"))
            configuration = .init(runtimePath: runtime, assetsPath: assets.path, customLibraryRoots: [],
                                  frameRate: 30, quality: .high, sceneQualityOptions: .init(), allowsSceneScripts: false)
        }
        let bytes = try await DesktopMobileRenditionRenderer(paths: paths).renderFullResolutionPreview(
            project: project, presentation: .default, userProperties: [:], sceneConfiguration: configuration)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertGreaterThan(image.width, 1)
        print("Recipient rendered \(project.title) at \(image.width) x \(image.height)")
    }

    private func transfer(_ source: URL, root: URL, settings: Bool = false, render: Bool = true) async throws -> WallpaperArchive.Installed {
        let project = try ProjectParser().parse(directoryURL: source)
        var item = WallpaperShareItem(project: project)
        if settings {
            item.values = ["speed": .number(0.8)]
            item.presentation = .init(zoom: 1.2)
            item.presets = [.capture(named: "Evening", presentation: .default,
                                     definitions: project.properties, overrides: item.values)]
        }
        let archive = root.appendingPathComponent("Out.keirawallpaper")
        let report = try await WallpaperArchive.export(item, to: archive)
        XCTAssertFalse(report.names.contains("notes.png"))
        XCTAssertTrue(report.names.contains("project.json"))
        let paths = KeiraFileSystemPaths(homeDirectory: root.appendingPathComponent("recipient"))
        let incoming = root.appendingPathComponent("Incoming.keirawallpaper")
        try fm.moveItem(at: archive, to: incoming)
        try fm.removeItem(at: source)
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        let result = try await WallpaperArchive.install(incoming, paths: paths)
        let duplicate = try await WallpaperArchive.install(incoming, paths: paths)
        try fm.removeItem(at: incoming)
        XCTAssertNotEqual(result.project.id, duplicate.project.id)
        XCTAssertTrue(result.project.canApply)
        XCTAssertNil(result.project.workshopID)
        XCTAssertTrue(WallpaperArchive.isManagedCopy(result.project))
        XCTAssertEqual(result.project.sourceWorkshopID, project.workshopID)
        XCTAssertEqual(result.project.contentRating, project.contentRating)
        let scan = LibraryScanner().scan(workshopContentDirectories: [], customRoots: [paths.importedWallpapersRoot],
                                         bundledProjectDirectory: nil)
        XCTAssertEqual(Set(scan.projects.map(\.id)), [result.project.id, duplicate.project.id])
        if render { try await verifyFrame(result.project, paths: paths) }
        return result
    }

    func testImageWorkshopAttributionDuplicateImportAndOrdinaryZIPTools() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("123456789")
            try writeJSON(["type": "image", "file": "art.png", "preview": "thumb.png", "title": "A/B",
                           "author": "Example", "workshopid": "123456789", "contentrating": "Everyone"],
                          to: source.appendingPathComponent("project.json"))
            for name in ["art.png", "thumb.png", "notes.png"] { try png().write(to: source.appendingPathComponent(name)) }
            try writeUTF8("private", to: source.appendingPathComponent(".env"))
            let item = WallpaperShareItem(project: try ProjectParser().parse(directoryURL: source))
            let reports = try await WallpaperSharing.prepare([item, item], folder: root, approved: [], ext: "zip")
            XCTAssertEqual(reports.map { $0.file.lastPathComponent }, ["AB.zip", "AB 2.zip"])
            XCTAssertEqual(reports[0].names, ["art.png", "project.json", "thumb.png"])
            try command("/usr/bin/unzip", ["-tq", "AB.zip"], cwd: root)
            try command("/usr/bin/unzip", ["-qq", "AB.zip", "-d", "folder"], cwd: root)
            let folder = root.appendingPathComponent("folder")
            let result = LibraryScanner().scan(workshopContentDirectories: [], customRoots: [folder], bundledProjectDirectory: nil)
            XCTAssertEqual(result.projects.first?.workshopID, "123456789")
            try command("/usr/bin/zip", ["-qr", "../standard.zip", "."], cwd: folder)
            let normal = try await WallpaperArchive.install(root.appendingPathComponent("standard.zip"),
                paths: .init(homeDirectory: root.appendingPathComponent("normal")))
            XCTAssertTrue(normal.project.canApply)
            let copy = try await transfer(source, root: root)
            let manifest = try Data(contentsOf: copy.project.directoryURL.appendingPathComponent("project.json"))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest) as? [String: Any])
            XCTAssertEqual(object["author"] as? String, "Example")
            XCTAssertEqual(object["keiraSourceWorkshopID"] as? String, "123456789")
        }
    }

    func testVideoWithoutSender() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("video")
            try writeJSON(["type": "video", "file": "clip.mov", "title": "Moving"], to: source.appendingPathComponent("project.json"))
            try await VideoWallpaperRendererTests.writeMovie(to: source.appendingPathComponent("clip.mov"))
            _ = try await transfer(source, root: root)
        }
    }

    func testWebResourcesAndPortableSettingsWithoutSender() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("web")
            try writeJSON(["type": "web", "file": "index.html", "title": "Web", "general": ["properties": [
                "speed": ["type": "slider", "value": 0.2, "min": 0, "max": 1]]]], to: source.appendingPathComponent("project.json"))
            try writeUTF8(#"<link rel="stylesheet" href="css/site.css"><body><script src="a.js"></script></body>"#,
                          to: source.appendingPathComponent("index.html"))
            try writeUTF8("body { background: url(../bg.png) }", to: source.appendingPathComponent("css/site.css"))
            try writeUTF8("document.body.dataset.ready = 'yes'", to: source.appendingPathComponent("a.js"))
            try writeUTF8("unrelated private draft", to: source.appendingPathComponent("Source.keira"))
            try png().write(to: source.appendingPathComponent("bg.png"))
            try png().write(to: source.appendingPathComponent("notes.png"))
            let copy = try await transfer(source, root: root, settings: true)
            XCTAssertTrue(fm.fileExists(atPath: copy.project.directoryURL.appendingPathComponent("bg.png").path))
            XCTAssertFalse(fm.fileExists(atPath: copy.project.directoryURL.appendingPathComponent("Source.keira").path))
            let suite = "Sharing-\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = WallpaperStore(settings: UserSettings(defaults: defaults), startsAutomatically: false,
                propertyPersistence: .init(fileURL: root.appendingPathComponent("properties.json")),
                presentationPersistence: .init(fileURL: root.appendingPathComponent("presentations.json")),
                discoverInstalledLibraries: false, macOSWallpaperDiscoverer: { [] })
            try store.restoreSharedSettings(copy)
            XCTAssertEqual(store.presets(for: copy.project).first?.name, "Evening")
            XCTAssertEqual(store.sharingItem(for: copy.project).values["speed"], .number(0.8))
            XCTAssertEqual(store.presentation(for: copy.project).zoom, 1.2)
            XCTAssertNil(store.selectedProjectID)
            XCTAssertNil(store.appliedProjectID)
        }
    }

    func testDownloadedWorkshopProjectAndNestedModules() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let paths = KeiraFileSystemPaths(homeDirectory: root.appendingPathComponent("sender"))
            let id = "94710012"
            let source = root.appendingPathComponent(id)
            try writeJSON(["type": "web", "title": "Module", "file": "index.html", "author": "Creator"],
                          to: source.appendingPathComponent("project.json"))
            try writeUTF8(#"<body><script type="module" src="js/main.js"></script></body>"#,
                          to: source.appendingPathComponent("index.html"))
            try writeUTF8("import './theme.js'", to: source.appendingPathComponent("js/main.js"))
            try writeUTF8("document.body.style.background = 'purple'", to: source.appendingPathComponent("js/theme.js"))
            try writeUTF8("private", to: source.appendingPathComponent("theme.js"))
            try WorkshopDownload(paths: paths).commit(source, id: id, kind: .web)
            let installed = try await transfer(paths.importedWallpapersRoot.appendingPathComponent(id), root: root)
            let folder = installed.project.directoryURL
            XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("js/theme.js").path))
            XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("theme.js").path))
            XCTAssertEqual(installed.project.sourceWorkshopID, id)
            XCTAssertNil(WorkshopReceipt.read(installed.project, paths: paths))
        }
    }

    func testEditableDraftAndBundledWallpaper() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let draft = EditorProject(scene: .example)
            let source = try EditorFiles.export(draft, preview: nil, into: root)
            let copy = try await transfer(source, root: root, render: false)
            XCTAssertEqual(try EditorFiles.load(copy.project.directoryURL.appendingPathComponent("Source.keira")), draft)
            XCTAssertFalse(WallpaperSharing.isArchive(copy.project.directoryURL.appendingPathComponent("Source.keira")))
            let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Sources/Keira/Resources/DemoWallpaper")
            let demo = root.appendingPathComponent("demo")
            try fm.copyItem(at: bundled, to: demo)
            let second = root.appendingPathComponent("second")
            try createDirectory(second)
            let bundledCopy = try await transfer(demo, root: second, render: false)

            // Exercise both archive round trips even on hosts without canvas readback.
            try await requireEditorCanvas()
            for (installed, base) in [(copy, root), (bundledCopy, second)] {
                let paths = KeiraFileSystemPaths(homeDirectory: base.appendingPathComponent("recipient"))
                try await verifyFrame(installed.project, paths: paths)
            }
        }
    }

    func testPackedCustomAndLooseScenesWithoutSender() async throws {
        for name in ["scene", "gifscene", "explicit", "loose"] {
            try await withTemporaryDirectory { temp in
                let root = temp.resolvingSymlinksInPath()
                let source = root.appendingPathComponent("source")
                try EditorSceneTemplate.write(title: name, width: 320, height: 180, background: 0xaa33aa, imageURL: nil, to: source)
                let package = source.appendingPathComponent("scene.pkg")
                if name == "loose" {
                    let folder = root.appendingPathComponent("unpacked")
                    try ScenePackageExtractor().extract(packageURL: package, to: folder)
                    try fm.removeItem(at: package)
                    for item in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                        try fm.moveItem(at: item, to: source.appendingPathComponent(item.lastPathComponent))
                    }
                } else if name == "explicit" {
                    try writeJSON(["type": "scene", "file": "scene.pkg", "title": name],
                                  to: source.appendingPathComponent("project.json"))
                } else if name == "gifscene" {
                    var data = try Data(contentsOf: package)
                    let range = try XCTUnwrap(data.range(of: Data("scene.json".utf8)))
                    data.replaceSubrange(range, with: Data("gifscene.json".utf8))
                    data[range.lowerBound - 4] = 13
                    try data.write(to: source.appendingPathComponent("gifscene.pkg"))
                    try Data("wrong".utf8).write(to: package)
                    try writeJSON(["type": "scene", "file": "gifscene.json", "title": name],
                                  to: source.appendingPathComponent("project.json"))
                }
                let copy = try await transfer(source, root: root)
                if name == "gifscene" {
                    XCTAssertEqual(copy.project.scenePackageURL?.lastPathComponent, "gifscene.pkg")
                    XCTAssertFalse(fm.fileExists(atPath: copy.project.directoryURL.appendingPathComponent("scene.pkg").path))
                } else if name == "loose" {
                    XCTAssertTrue(fm.fileExists(atPath: copy.project.directoryURL.appendingPathComponent("materials/canvas.json").path))
                    XCTAssertFalse(fm.fileExists(atPath: copy.project.directoryURL.appendingPathComponent("scene.pkg").path))
                }
            }
        }
    }
}

extension WallpaperSharingTests {
    func testMaliciousArchivesAreRejectedBeforeInstallation() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let paths = KeiraFileSystemPaths(homeDirectory: root.appendingPathComponent("recipient"))
            let source = root.appendingPathComponent("project")
            try writeJSON(["type": "web", "file": "index.html"], to: source.appendingPathComponent("project.json"))
            try writeUTF8("<body>safe</body>", to: source.appendingPathComponent("index.html"))
            let url = root.appendingPathComponent("bad.zip")
            try WallpaperZIP.write(root: source, names: ["project.json", "index.html"], to: url)
            let good = try Data(contentsOf: url)
            let header = try XCTUnwrap(good.range(of: Data([0x50, 0x4b, 1, 2]))).lowerBound
            var traversal = good
            for offset in [30, header + 46] {
                traversal.replaceSubrange(offset..<(offset + 10), with: Data("../bad.htm".utf8))
            }
            var symlink = good
            symlink[header + 41] = 0xa1
            var encrypted = good
            encrypted[header + 8] = 1
            var size = good
            size[header + 27] = 255
            var corrupt = good
            corrupt[40] ^= 1
            var mismatch = good
            mismatch[30] = 65
            for bytes in [traversal, symlink, encrypted, size, corrupt, mismatch, Data(good.dropLast()), Data()] {
                try bytes.write(to: url)
                do {
                    _ = try await WallpaperArchive.install(url, paths: paths)
                    XCTFail("Accepted malformed ZIP")
                } catch {}
            }
            for (kind, file) in [("application", "index.html"), ("scene", "broken.json"), ("video", "../a.mp4"),
                                 ("web", "absent.html"), ("web", "index.html")] {
                try writeJSON(["type": kind, "file": file], to: source.appendingPathComponent("project.json"))
                try writeUTF8("bad package", to: source.appendingPathComponent("broken.pkg"))
                try writeUTF8(#"<img src="missing.png">"#, to: source.appendingPathComponent("index.html"))
                try fm.removeItem(at: url)
                try WallpaperZIP.write(root: source, names: ["project.json", "index.html", "broken.pkg"], to: url)
                do {
                    _ = try await WallpaperArchive.install(url, paths: paths)
                    XCTFail("Accepted unsafe or incomplete \(kind)")
                } catch {}
            }
            XCTAssertFalse(fm.fileExists(atPath: paths.importedWallpapersRoot.path))
            let staging = paths.applicationSupportRoot.appendingPathComponent("DownloadStaging")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: staging.path), [])
        }
    }

    func testExternalImageRequiresApprovalAndCannotLeaveSenderPaths() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("project")
            let photo = root.appendingPathComponent("personal.png")
            try png().write(to: photo)
            try writeJSON(["type": "web", "file": "index.html", "general": ["properties": [
                "photo": ["type": "file", "value": ""]]]], to: source.appendingPathComponent("project.json"))
            try writeUTF8("<body>photo</body>", to: source.appendingPathComponent("index.html"))
            let project = try ProjectParser().parse(directoryURL: source)
            let item = WallpaperShareItem(project: project, values: ["photo": .string(photo.path)])
            let archive = root.appendingPathComponent("wallpaper.zip")
            do {
                _ = try await WallpaperArchive.export(item, to: archive)
                XCTFail("Accepted unapproved file")
            } catch {}
            _ = try await WallpaperArchive.export(item, to: archive, approvedFiles: [photo.path])
            XCTAssertNil(try Data(contentsOf: archive).range(of: Data(photo.path.utf8)))
            try fm.removeItem(at: photo)
            try fm.removeItem(at: source)
            let result = try await WallpaperArchive.install(archive, paths: .init(homeDirectory: root))
            let values = WorkshopPreset.imageOverrides(result.project.properties, in: result.project.directoryURL)
            let path = try XCTUnwrap(values["photo"]?.stringValue)
            XCTAssertTrue(path.hasPrefix(result.project.directoryURL.path + "/preset-"))
            XCTAssertTrue(fm.fileExists(atPath: path))
        }
    }

    func testLinksSecretsDependenciesAndInterruptedCopies() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("source")
            let page = source.appendingPathComponent("index.html")
            let manifest = source.appendingPathComponent("project.json")
            let url = root.appendingPathComponent("out.zip")
            try writeJSON(["type": "web", "file": "index.html"], to: manifest)
            try writeUTF8("<body>safe</body>", to: page)
            let item = WallpaperShareItem(project: try ProjectParser().parse(directoryURL: source))
            let task = Task {
                try Task.checkCancellation()
                return try await WallpaperArchive.export(item, to: url)
            }
            task.cancel()
            do { _ = try await task.value; XCTFail("Cancelled export succeeded") } catch is CancellationError {}
            for update in [["dependency": "123"], ["visibility": "private"], ["preview": "missing.png"],
                           ["token": "sensitive"], ["description": "file:///Users/example/secret"]] {
                try writeJSON(update.merging(["type": "web", "file": "index.html"]) { a, _ in a }, to: manifest)
                do { _ = try await WallpaperArchive.export(item, to: url); XCTFail("Unexpected export \(update.keys)") } catch {}
            }
            try writeJSON(["type": "web", "file": "index.html"], to: manifest)
            try writeUTF8(#"<img src="art/photo.png">"#, to: page)
            try png().write(to: root.appendingPathComponent("photo.png"))
            try fm.createSymbolicLink(at: source.appendingPathComponent("art"), withDestinationURL: root)
            do { _ = try await WallpaperArchive.export(item, to: url); XCTFail("Followed linked directory") } catch {}
            XCTAssertFalse(fm.fileExists(atPath: url.path))
        }
    }
}

extension WallpaperSharingTests {
    func testFinderTypeIsNarrowAndOrdinaryZIPStaysAnImportChoice() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("script/lib/Keira-Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let types = try XCTUnwrap(plist["UTExportedTypeDeclarations"] as? [[String: Any]])
        let documents = try XCTUnwrap(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let id = WallpaperSharing.type.identifier
        XCTAssertEqual(documents.compactMap { $0["LSItemContentTypes"] as? [String] }, [[id]])
        let type = try XCTUnwrap(types.first { $0["UTTypeIdentifier"] as? String == id })
        let tags = try XCTUnwrap(type["UTTypeTagSpecification"] as? [String: Any])
        XCTAssertEqual(tags["public.filename-extension"] as? [String], ["keirawallpaper"])
        XCTAssertTrue(WallpaperSharing.isArchive(root.appendingPathComponent("a.ZIP")))
        XCTAssertTrue(WallpaperSharing.isArchive(root.appendingPathComponent("a.keirawallpaper")))
        XCTAssertFalse(WallpaperSharing.isArchive(root.appendingPathComponent("a.keira")))
        XCTAssertFalse(WallpaperSharing.isArchive(try XCTUnwrap(URL(string: "https://example.org/a.keirawallpaper"))))
    }

    func testSystemCatalogExplainsTheRequiredAssetAndNeverCopiesItsDirectory() async throws {
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let project = WallpaperProject(id: "macos-picture:1", directoryURL: root, title: "Test Picture",
                                           kind: .image, entryURL: root.appendingPathComponent("poster.png"), sourceHint: .macOS)
            let archive = root.appendingPathComponent("wallpaper.zip")
            do {
                _ = try await WallpaperArchive.export(.init(project: project), to: archive)
                XCTFail("Copied a system picture")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("Test Picture"))
                XCTAssertFalse(fm.fileExists(atPath: archive.path))
            }
        }
    }

    func testBoundedPathsAndMalformedPackages() async throws {
        for path in ["", ".", "../file", "/tmp/p.png", "C:/drive", "web\\..\\index", "a//b", ".env",
                     "a/./b", "a/..", "a\0b", String(repeating: "z", count: 256), String(repeating: "d/", count: 48) + "file"] {
            XCTAssertThrowsError(try WallpaperZIP.checkPath(path))
        }
        try await withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let folder = root.appendingPathComponent("badscene")
            try writeJSON(["type": "scene", "file": "custom.json"], to: folder.appendingPathComponent("project.json"))
            let entry = folder.appendingPathComponent("custom.json")
            try writeUTF8(#"{"objects":[{"image":"missing.png"}]}"#, to: entry)
            let item = WallpaperShareItem(project: try ProjectParser().parse(directoryURL: folder))
            let zip = root.appendingPathComponent("bad.keirawallpaper")
            do { _ = try await WallpaperArchive.export(item, to: zip); XCTFail("Missing Scene texture") }
            catch { XCTAssertTrue(error.localizedDescription.contains("missing.png")) }
            try writeUTF8(#"{"objects":[]}"#, to: entry)
            try writeUTF8("invalid", to: folder.appendingPathComponent("custom.pkg"))
            do { _ = try await WallpaperArchive.export(item, to: zip); XCTFail("Fell back past broken package") } catch {}
            XCTAssertFalse(fm.fileExists(atPath: zip.path))
        }
    }
}
