import Foundation
import Observation
import XCTest
@testable import Keira

final class WallpaperStoreRefreshPublicationTests: XCTestCase {
    @MainActor
    func testSelectionAndInspectorShareValidatedAvailabilityOnTheFirstFrame() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let first = try makeProject(in: library, name: "First", previewBytes: "a")
            let other = try makeProject(in: library, name: "Other", previewBytes: "b")
            let store = try makeStore(root: root, library: library, startsAutomatically: false)
            await store.refreshAndWait()
            let a = try XCTUnwrap(store.project(withID: first.id))
            let b = try XCTUnwrap(store.project(withID: other.id))
            store.select(project: a)
            XCTAssertTrue(store.selectedProjectCanApply)
            store.select(project: b)
            XCTAssertEqual(store.selectedProjectID, b.id)
            XCTAssertTrue(store.selectedProjectCanApply)
            try FileManager.default.removeItem(at: XCTUnwrap(a.entryURL))
            store.select(project: a)
            XCTAssertEqual(store.selectedProjectID, a.id)
            XCTAssertFalse(a.canApply)
            XCTAssertFalse(store.selectedProjectCanApply)
            try FileManager.default.createSymbolicLink(at: XCTUnwrap(a.entryURL), withDestinationURL: XCTUnwrap(b.entryURL))
            XCTAssertFalse(a.canApply)
            XCTAssertNil(store.appliedProjectID)
        }
    }

    @MainActor
    func testUnchangedRefreshDoesNotRepublishCatalogOrAdvancePreviewRevision() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            _ = try makeProject(in: library, name: "still", previewBytes: "preview-a")
            let store = try makeStore(root: root, library: library)
            await store.refreshAndWait()

            let initialProjects = store.projects
            let initialMetadata = store.projectMetadataByID
            let initialPreviewRevision = store.libraryContentGeneration
            let publishedChanges = LockedCounter()
            withObservationTracking {
                _ = store.projects
                _ = store.projectMetadataByID
                _ = store.propertyValues
            } onChange: {
                publishedChanges.increment()
            }

            await store.refreshAndWait()

            XCTAssertEqual(publishedChanges.value, 0)
            XCTAssertEqual(store.projects, initialProjects)
            XCTAssertEqual(store.projectMetadataByID, initialMetadata)
            XCTAssertEqual(store.libraryContentGeneration, initialPreviewRevision)
        }
    }

    @MainActor
    func testEmptyResultsDistinguishFilteredFavoritesAndCollectionsFromEmptySources() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let project = try makeProject(in: library, name: "Coast", previewBytes: "fixture")
            let store = try makeStore(root: root, library: library, startsAutomatically: false)
            await store.refreshAndWait()
            let grid = LibraryGridView(store: store)
            store.libraryFilter = .favorites
            XCTAssertEqual(grid.emptyMessage.title, "No Favorite Wallpapers")
            store.setFavorite(true, for: [project.id])
            store.searchText = "mountains"
            XCTAssertTrue(store.visibleProjects.isEmpty)
            XCTAssertEqual(grid.emptyMessage.title, "No Search Results")

            let collection = WallpaperPlaylist(name: "Coast", items: [.init(wallpaperID: project.id)])
            XCTAssertTrue(store.savePlaylist(collection))
            store.selectLibraryPlaylist(collection.id)
            store.searchText = ""
            store.libraryQuery.selectedKinds = [.video]
            XCTAssertTrue(store.visibleProjects.isEmpty)
            XCTAssertEqual(grid.emptyMessage.title, "No Matching Wallpapers")
            store.clearLibraryFacets()
            XCTAssertEqual(store.visibleProjects.map(\.id), [project.id])
            XCTAssertEqual(store.selectedLibraryPlaylistID, collection.id)
            XCTAssertNil(store.appliedProjectID)
        }
    }

    @MainActor
    func testCollectionSelectionTracksFilteredAndReplacedCatalogItems() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let old = try makeProject(in: library, name: "first", previewBytes: "a")
            let kept = try makeProject(in: library, name: "second", previewBytes: "b")
            let store = try makeStore(root: root, library: library)
            await store.refreshAndWait()
            store.searchText = "no-matching-wallpaper"
            for id in [old.id, kept.id, old.id] {
                store.selectFromPlaylist(project: try XCTUnwrap(store.project(withID: id)))
                XCTAssertEqual(store.selectedProject?.id, id)
                XCTAssertNil(store.selectedVisibleProjectIndex)
            }

            try FileManager.default.removeItem(at: old.previewURL.deletingLastPathComponent())
            let new = try makeProject(in: library, name: "third", previewBytes: "c")
            await store.refreshAndWait()
            XCTAssertNil(store.project(withID: old.id))
            XCTAssertEqual(store.project(withID: kept.id)?.title, "second")
            XCTAssertEqual(store.project(withID: new.id)?.title, "third")
        }
    }

    @MainActor
    func testPreviewReplacementAtSameURLAdvancesPreviewRevision() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let project = try makeProject(
                in: library,
                name: "replace-preview",
                previewBytes: "preview-a"
            )
            let store = try makeStore(root: root, library: library)
            await store.refreshAndWait()
            let initialProjects = store.projects
            let initialPreviewRevision = store.libraryContentGeneration

            // Atomic replacement preserves the path and byte count while giving
            // the source a new file identity. The explicit date avoids relying
            // on filesystem timestamp granularity in the regression test.
            try Data("preview-b".utf8).write(to: project.previewURL, options: .atomic)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: 120)],
                ofItemAtPath: project.previewURL.path
            )

            await store.refreshAndWait()

            XCTAssertEqual(store.projects, initialProjects)
            XCTAssertEqual(store.libraryContentGeneration, initialPreviewRevision + 1)
        }
    }

    @MainActor
    func testRefreshSeedsDefaultsForEveryProjectInOneMergedSnapshot() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let first = try makeProject(
                in: library,
                name: "first",
                previewBytes: "preview-a",
                defaultSpeed: 1
            )
            let second = try makeProject(
                in: library,
                name: "second",
                previewBytes: "preview-b",
                defaultSpeed: 2
            )
            let store = try makeStore(root: root, library: library)

            await store.refreshAndWait()

            XCTAssertEqual(store.propertyValues[first.id]?["speed"], .number(1))
            XCTAssertEqual(store.propertyValues[second.id]?["speed"], .number(2))
        }
    }

    @MainActor
    func testLegacySnapshotsKeepDifferentChoicesAndReleaseUneditedDefaults() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let edited = try makeProject(in: library, name: "edited", previewBytes: "a", defaultSpeed: 1)
            let other = try makeProject(in: library, name: "other", previewBytes: "b", defaultSpeed: 2)
            let disk = WallpaperPropertyPersistence(fileURL: root.appendingPathComponent("properties.json"))
            try disk.save([edited.id: ["speed": .number(9)], other.id: ["speed": .number(2)]])
            let store = try makeStore(root: root, library: library, startsAutomatically: false)
            await store.refreshAndWait()
            store.flushPropertyPersistence()
            XCTAssertEqual(try disk.load(), [edited.id: ["speed": .number(9)]])
            _ = try makeProject(in: library, name: "other", previewBytes: "b", defaultSpeed: 7)
            let reopened = try makeStore(root: root, library: library, startsAutomatically: false)
            await reopened.refreshAndWait()
            XCTAssertEqual(reopened.propertyValues[edited.id]?["speed"], .number(9))
            XCTAssertEqual(reopened.propertyValues[other.id]?["speed"], .number(7))
        }
    }

    @MainActor
    func testQuitFlushRetainsOnlyEditsAndRefreshesUntouchedDefaults() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let edited = try makeProject(in: library, name: "edited", previewBytes: "a", defaultSpeed: 1)
            let other = try makeProject(in: library, name: "other", previewBytes: "b", defaultSpeed: 2)
            let store = try makeStore(root: root, library: library, startsAutomatically: false)
            let disk = WallpaperPropertyPersistence(fileURL: root.appendingPathComponent("properties.json"))
            await store.refreshAndWait()
            let project = try XCTUnwrap(store.project(withID: edited.id))
            let speed = try XCTUnwrap(project.properties.first)
            store.setPropertyValue(.number(3), for: speed, in: project)
            store.setPropertyValue(.number(4), for: speed, in: project)
            store.flushPropertyPersistence()
            XCTAssertEqual(try disk.load(), [edited.id: ["speed": .number(4)]])

            _ = try makeProject(in: library, name: "other", previewBytes: "b", defaultSpeed: 50)
            await store.refreshAndWait()
            XCTAssertEqual(store.propertyValues[other.id]?["speed"], .number(50))
            XCTAssertEqual(store.propertyValues[edited.id]?["speed"], .number(4))
            let reopened = try makeStore(root: root, library: library, startsAutomatically: false)
            await reopened.refreshAndWait()
            XCTAssertEqual(reopened.propertyValues[other.id]?["speed"], .number(50))
            XCTAssertEqual(reopened.propertyValues[edited.id]?["speed"], .number(4))
            reopened.resetProperty(speed, in: project)
            reopened.flushPropertyPersistence()
            XCTAssertEqual(try disk.load(), [:])
        }
    }

    @MainActor
    func testResetAllNeverTreatsManifestPathsAsFileSelections() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let directory = library.appendingPathComponent("web", isDirectory: true)
            try writeUTF8("<html></html>", to: directory.appendingPathComponent("index.html"))
            try writeJSON(["title": "Web", "type": "web", "file": "index.html",
                           "general": ["properties": [
                            "image": ["type": "file", "value": "/untrusted/photo"],
                            "slides": ["type": "directory", "value": "/untrusted/folder"]
                           ]]], to: directory.appendingPathComponent("project.json"))
            let store = try makeStore(root: root, library: library, startsAutomatically: false)
            await store.refreshAndWait()
            let project = try XCTUnwrap(store.projects.first { $0.title == "Web" })
            XCTAssertFalse(store.hasModifiedProperties(in: project))
            for property in project.properties {
                store.setPropertyValue(.string(directory.path), for: property, in: project)
            }
            XCTAssertTrue(store.hasModifiedProperties(in: project))
            store.resetAllProperties(in: project)
            XCTAssertEqual(store.propertyValues[project.id], ["image": .string(""), "slides": .string("")])
            XCTAssertFalse(store.hasModifiedProperties(in: project))
            store.flushPropertyPersistence()
        }
    }

    @MainActor
    func testLibraryFilterCountSnapshotTracksFavoriteAndHiddenChanges() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let item = try makeProject(
                in: library,
                name: "counted",
                previewBytes: "preview-a"
            )
            let store = try makeStore(root: root, library: library)
            await store.refreshAndWait()
            let project = try XCTUnwrap(store.projects.first { $0.id == item.id })
            let initialAll = store.projectCount(for: .all)
            let initialFavorites = store.projectCount(for: .favorites)
            let initialHidden = store.projectCount(for: .hidden)
            let initialImages = store.projectCount(for: .image)

            store.setFavorite(true, for: project)

            XCTAssertEqual(store.projectCount(for: .all), initialAll)
            XCTAssertEqual(store.projectCount(for: .favorites), initialFavorites + 1)
            XCTAssertEqual(store.projectCount(for: .image), initialImages)

            store.setHidden(true, for: project)

            XCTAssertEqual(store.projectCount(for: .all), initialAll - 1)
            XCTAssertEqual(store.projectCount(for: .favorites), initialFavorites)
            XCTAssertEqual(store.projectCount(for: .hidden), initialHidden + 1)
            XCTAssertEqual(store.projectCount(for: .image), initialImages - 1)
        }
    }

    @MainActor
    func testWallpaperDropUsesOriginalSelectionInGridOrderAndSkipsDuplicates() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let ids = try ["one", "two", "three", "four"].map {
                try makeProject(in: library, name: $0, previewBytes: "preview").id
            }
            let store = try makeStore(root: root, library: library, startsAutomatically: false)
            await store.refreshAndWait()
            let grid = store.visibleProjects.filter { ids.contains($0.id) }
            guard grid.count == 4 else { return XCTFail("Missing fixture wallpapers") }
            let destination = try XCTUnwrap(store.createPlaylist(name: "Target", projectIDs: [grid[1].id]))
            store.select(project: grid[2])
            store.select(project: grid[1], modifiers: .command)
            store.select(project: grid[0], modifiers: .command)

            _ = store.beginWallpaperDrag(grid[3])
            let previous = try XCTUnwrap(store.wallpaperDrag)
            XCTAssertEqual(previous.projectIDs, [grid[3].id])
            _ = store.beginWallpaperDrag(grid[0])
            let current = try XCTUnwrap(store.wallpaperDrag)
            XCTAssertEqual(current.projectIDs, grid.prefix(3).map(\.id))
            store.select(project: grid[3])
            store.finishWallpaperDrop(previous.token, into: destination)
            XCTAssertEqual(store.playlist(withID: destination)?.items.count, 1)
            store.finishWallpaperDrop(current.token, into: destination)
            XCTAssertNil(store.wallpaperDrag)
            XCTAssertEqual(store.playlist(withID: destination)?.items.map(\.wallpaperID),
                           [grid[1].id, grid[0].id, grid[2].id])
            XCTAssertEqual(store.selectedProjectIDs, [grid[3].id])
            XCTAssertNil(store.selectedLibraryPlaylistID)
        }
    }

    @MainActor
    func testBatchActionsRespectSelectionAndPreserveLibraryAndSchedule() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let ids = try ["a", "b", "c"].map {
                try makeProject(in: library, name: $0, previewBytes: "preview").id
            }
            let store = try makeStore(root: root, library: library, startsAutomatically: false)
            await store.refreshAndWait()
            let projects = try ids.map { id in try XCTUnwrap(store.project(withID: id)) }
            store.select(project: projects[0])
            store.select(project: projects[1], modifiers: .command)
            let selected = store.selectedProjectIDs(including: projects[0])
            XCTAssertEqual(Set(selected), Set(ids.prefix(2)))
            XCTAssertEqual(store.selectedProjectIDs(including: projects[2]), [ids[2]])
            store.setFavorite(true, for: selected)
            store.setHidden(true, for: selected)
            XCTAssertTrue(Set(selected).isDisjoint(with: store.visibleProjects.map(\.id)))
            XCTAssertTrue(store.visibleProjects.contains { $0.id == ids[2] })
            store.libraryFilter = .hidden
            store.changeLibrarySelection(.selectAll)
            XCTAssertEqual(Set(store.selectedProjects.map(\.id)), Set(selected))
            store.setHidden(false, for: store.selectedProjects.map(\.id))
            XCTAssertTrue(store.hiddenProjectIDs.isEmpty)
            XCTAssertEqual(store.favoriteProjectIDs, Set(selected))
            store.libraryFilter = .all

            let entries = ids.map { WallpaperPlaylistItem(wallpaperID: $0) }
            let window = PlaylistScheduleWindow(startMinuteOfDay: 60, endMinuteOfDay: 90,
                                                rotationInterval: 60, itemIDs: entries.map(\.id))
            let collection = WallpaperPlaylist(name: "Batch", items: entries, scheduleWindows: [window])
            XCTAssertTrue(store.savePlaylist(collection))
            store.selectLibraryPlaylist(collection.id)
            store.removeProjectIDs(selected, from: collection.id)
            let saved = try XCTUnwrap(store.playlist(withID: collection.id))
            XCTAssertEqual(saved.items, [entries[2]])
            XCTAssertEqual(saved.scheduleWindows.first?.itemIDs, [entries[2].id])
            XCTAssertEqual(store.visibleProjects.map(\.id), [ids[2]])
            XCTAssertTrue(ids.allSatisfy { store.project(withID: $0) != nil })
        }
    }

    @MainActor
    private func makeStore(root: URL, library: URL, startsAutomatically: Bool = true) throws -> WallpaperStore {
        let suiteName = "Keira.RefreshPublicationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        let settings = UserSettings(defaults: defaults)
        settings.automaticallyRefresh = false
        settings.addLibraryRoot(library)
        return WallpaperStore(
            settings: settings,
            startsAutomatically: startsAutomatically,
            propertyPersistence: WallpaperPropertyPersistence(
                fileURL: root.appendingPathComponent("properties.json")
            ),
            presentationPersistence: WallpaperPresentationPersistence(
                fileURL: root.appendingPathComponent("presentation.json")
            ),
            applicationRulesPersistence: ApplicationRulesPersistence(
                fileURL: root.appendingPathComponent("rules.json")
            ),
            favoritesPersistence: WallpaperFavoritesPersistence(
                fileURL: root.appendingPathComponent("favorites.json")
            ),
            hiddenPersistence: WallpaperHiddenPersistence(
                fileURL: root.appendingPathComponent("hidden.json")
            ),
            playlistPersistence: PlaylistPersistence(
                fileURL: root.appendingPathComponent("playlists.json")
            ),
            discoverInstalledLibraries: false,
            macOSWallpaperDiscoverer: { [] }
        )
    }

    private func makeProject(
        in library: URL,
        name: String,
        previewBytes: String,
        defaultSpeed: Double? = nil
    ) throws -> (id: String, previewURL: URL) {
        let projectDirectory = library.appendingPathComponent(name, isDirectory: true)
        let entryURL = projectDirectory.appendingPathComponent("wallpaper.png")
        let previewURL = projectDirectory.appendingPathComponent("preview.png")
        var manifest: [String: Any] = [
            "title": name,
            "type": "image",
            "file": entryURL.lastPathComponent,
            "preview": previewURL.lastPathComponent,
            "contentrating": "Everyone",
        ]
        if let defaultSpeed {
            manifest["general"] = [
                "properties": [
                    "speed": [
                        "text": "Speed",
                        "type": "slider",
                        "value": defaultSpeed,
                    ],
                ],
            ]
        }
        try writeJSON(manifest, to: projectDirectory.appendingPathComponent("project.json"))
        try writeUTF8("wallpaper", to: entryURL)
        try writeUTF8(previewBytes, to: previewURL)
        return (
            projectDirectory.standardizedFileURL.resolvingSymlinksInPath().path,
            previewURL
        )
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
