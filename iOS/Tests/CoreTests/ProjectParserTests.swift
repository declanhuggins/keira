import Foundation
import Testing
@testable import KeiraCore

struct ProjectParserTests {
    @Test func parsesAContainedVideoProject() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("1234", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: root.appendingPathComponent("wallpaper.mp4"))
        try Data("preview".utf8).write(to: root.appendingPathComponent("preview.jpg"))
        try Data(#"""
        {
          "title": "Northern Lights",
          "type": "video",
          "file": "wallpaper.mp4",
          "preview": "preview.jpg",
          "contentrating": "everyone",
          "tags": ["Nature", "Nature"]
        }
        """#.utf8).write(to: root.appendingPathComponent("project.json"))

        let project = try ProjectParser().parse(directoryURL: root)
        #expect(project.id == "1234")
        #expect(project.kind == .video)
        #expect(project.tags == ["Nature"])
        #expect(project.mobilePlaybackSupport == .native)
    }

    @Test func rejectsTraversal() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"title":"Bad","type":"image","file":"../outside.jpg"}"#.utf8)
            .write(to: root.appendingPathComponent("project.json"))

        #expect(throws: ProjectParserError.self) {
            try ProjectParser().parse(directoryURL: root)
        }
    }

    @Test func boundsUntrustedDisplayMetadataByUTF8Bytes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let oversizedTitle = String(repeating: "é", count: 10_000)
        let oversizedSummary = String(repeating: "description ", count: 10_000)
        let manifest: [String: Any] = [
            "title": oversizedTitle,
            "description": oversizedSummary,
            "type": "image",
            "file": "wallpaper.jpg",
            "contentrating": "everyone",
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: root.appendingPathComponent("project.json"))
        try Data("image".utf8).write(to: root.appendingPathComponent("wallpaper.jpg"))

        let project = try ProjectParser().parse(directoryURL: root)
        #expect(project.title.utf8.count <= ProjectParser.maximumTitleBytes)
        #expect(project.summary?.utf8.count ?? 0 <= ProjectParser.maximumSummaryBytes)
    }

    @Test func rejectsSymbolicLinkManifest() throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = container.appendingPathComponent("item", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let outside = container.appendingPathComponent("outside.json")
        try Data(#"{"title":"Outside","type":"image"}"#.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("project.json"),
            withDestinationURL: outside
        )

        #expect(throws: ProjectParserError.unsafeManifest) {
            try ProjectParser().parse(directoryURL: root)
        }
    }

    @Test func compositeLibraryPrefersEarlierRootForMatchingWorkshopID() async throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        let desktopRoot = container.appendingPathComponent("desktop", isDirectory: true)
        let previewRoot = container.appendingPathComponent("previews", isDirectory: true)
        for (root, title) in [(desktopRoot, "Complete Project"), (previewRoot, "Still Preview")] {
            let item = root.appendingPathComponent("5678", isDirectory: true)
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
            let manifest = #"{"title":"\#(title)","type":"image","file":"wallpaper.jpg","workshopid":"5678","contentrating":"everyone"}"#
            try Data(manifest.utf8).write(to: item.appendingPathComponent("project.json"))
            try Data("image".utf8).write(to: item.appendingPathComponent("wallpaper.jpg"))
        }

        let result = await LocalWallpaperLibrary(roots: [desktopRoot, previewRoot]).scan()
        #expect(result.projects.count == 1)
        #expect(result.projects.first?.id == "5678")
        #expect(result.projects.first?.title == "Complete Project")
    }

    @Test func localLibraryDeletesOnlyItsDirectParsedChildren() async throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        let root = container.appendingPathComponent("library", isDirectory: true)
        let item = root.appendingPathComponent("5678", isDirectory: true)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        try Data(#"{"title":"Delete Me","type":"image","file":"wallpaper.jpg","contentrating":"everyone"}"#.utf8)
            .write(to: item.appendingPathComponent("project.json"))
        try Data("image".utf8).write(to: item.appendingPathComponent("wallpaper.jpg"))
        let library = LocalWallpaperLibrary(root: root)
        let project = try #require(await library.scan().projects.first)

        try await library.remove(project)
        #expect(!FileManager.default.fileExists(atPath: item.path))

        let outside = WallpaperProject(
            id: "outside",
            directoryURL: container,
            title: "Outside",
            kind: .image
        )
        await #expect(throws: LocalWallpaperLibraryError.self) {
            try await library.remove(outside)
        }
        #expect(FileManager.default.fileExists(atPath: container.path))
    }

    @Test func localLibraryDeletionRemovesMatchingRenditionsAcrossRoots() async throws {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: container) }
        let desktopRoot = container.appendingPathComponent("desktop", isDirectory: true)
        let previewRoot = container.appendingPathComponent("previews", isDirectory: true)
        let desktopItem = desktopRoot.appendingPathComponent("5678", isDirectory: true)
        let previewItem = previewRoot.appendingPathComponent("5678", isDirectory: true)
        for item in [desktopItem, previewItem] {
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
            try Data(#"{"title":"Duplicate","type":"image","file":"wallpaper.jpg","contentrating":"everyone"}"#.utf8)
                .write(to: item.appendingPathComponent("project.json"))
            try Data("image".utf8).write(to: item.appendingPathComponent("wallpaper.jpg"))
        }
        let library = LocalWallpaperLibrary(roots: [desktopRoot, previewRoot])
        let project = try #require(await library.scan().projects.first)

        try await library.remove(project)

        #expect(!FileManager.default.fileExists(atPath: desktopItem.path))
        #expect(!FileManager.default.fileExists(atPath: previewItem.path))
        #expect(await library.scan().projects.isEmpty)
    }
}
