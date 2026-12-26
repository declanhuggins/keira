import Foundation
import XCTest
@testable import Keira

final class SceneApplyStateTests: XCTestCase {
    @MainActor
    func testPlaybackDefaultsOnWithoutGrantingScriptsOrAudioAndRespectsExplicitOptOut() throws {
        let suite = "Keira.PlaybackDefaults.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = UserSettings(defaults: defaults)
        XCTAssertTrue(settings.enablesExperimentalSceneRuntime)
        XCTAssertFalse(settings.allowsSceneScripts)
        XCTAssertFalse(settings.allowsSceneAudioResponse)
        XCTAssertFalse(settings.allowsSceneMediaIntegration)
        settings.enablesExperimentalSceneRuntime = false
        XCTAssertFalse(UserSettings(defaults: defaults).enablesExperimentalSceneRuntime)
    }

    @MainActor
    func testBurstKeepsIssuedSceneCommandAndOnlyNewestWaitingSelection() async {
        let handoff = SceneApplyHandoff()
        let (stream, events) = AsyncStream<String>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let project = WallpaperProject(id: "issued", directoryURL: FileManager.default.temporaryDirectory,
                                       title: "Issued", kind: .scene)
        handoff.submit {
            try? await handoff.withProvider(.init(project: project, remember: true)) {
                events.yield("issued")
                for await _ in gate { break }
                events.yield(Task.isCancelled ? "cancelled" : "ready")
            }
        }
        var iterator = stream.makeAsyncIterator()
        let issued = await iterator.next()
        XCTAssertEqual(issued, "issued")
        for i in 1...10 {
            handoff.submit { events.yield("selected-\(i)") }
        }
        release.finish()
        let finished = await iterator.next()
        let latest = await iterator.next()
        XCTAssertEqual(finished, "ready")
        XCTAssertEqual(latest, "selected-10")
        handoff.cancel()
    }

    @MainActor
    func testStartingAnotherSceneReplacesProjectSpecificPendingStateImmediately() async throws {
        try await withTemporaryDirectory { directory in
            let suiteName = "Keira.SceneApplyStateTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let settings = UserSettings(defaults: defaults)
            settings.enablesExperimentalSceneRuntime = true
            let store = WallpaperStore(
                settings: settings,
                propertyPersistence: WallpaperPropertyPersistence(
                    fileURL: directory.appendingPathComponent("properties.json")
                ),
                applicationRulesPersistence: ApplicationRulesPersistence(
                    fileURL: directory.appendingPathComponent("rules.json")
                )
            )
            let first = try makeScene(id: "first", under: directory)
            let replacement = try makeScene(id: "replacement", under: directory)

            store.apply(project: first, remember: false)
            XCTAssertTrue(store.isApplyingScene)
            XCTAssertEqual(store.applyingSceneProjectID, first.id)
            XCTAssertEqual(store.applyLifecycle, .loading(projectID: first.id))

            store.apply(project: replacement, remember: false)
            XCTAssertTrue(store.isApplyingScene)
            XCTAssertEqual(store.applyingSceneProjectID, replacement.id)
            XCTAssertEqual(store.applyLifecycle, .loading(projectID: replacement.id))

            store.clearWallpaper()
            XCTAssertEqual(store.stoppedProjectID, replacement.id)
            XCTAssertNil(store.appliedProjectID)
            XCTAssertNil(settings.lastAppliedProjectID)
            XCTAssertFalse(store.isApplyingScene)
            XCTAssertNil(store.applyingSceneProjectID)
            XCTAssertEqual(store.applyLifecycle, .idle)
        }
    }

    @MainActor
    func testCollectionSelectionRespectsAutoApplyAndChecksFilesBeforeReplacingPendingScene() throws {
        try withTemporaryDirectory { root in
            let suite = "Keira.CollectionSceneTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = UserSettings(defaults: defaults)
            settings.enablesExperimentalSceneRuntime = true
            let store = WallpaperStore(
                settings: settings,
                propertyPersistence: WallpaperPropertyPersistence(fileURL: root.appendingPathComponent("values.json")),
                applicationRulesPersistence: ApplicationRulesPersistence(fileURL: root.appendingPathComponent("rules.json")),
                favoritesPersistence: WallpaperFavoritesPersistence(fileURL: root.appendingPathComponent("favorites.json")),
                hiddenPersistence: WallpaperHiddenPersistence(fileURL: root.appendingPathComponent("hidden.json")),
                playlistPersistence: PlaylistPersistence(fileURL: root.appendingPathComponent("collections.json"))
            )
            defer { store.clearWallpaper() }
            let first = try makeScene(id: "first", under: root)
            let second = try makeScene(id: "second", under: root)
            store.selectFromPlaylist(project: first)
            XCTAssertEqual(store.applyLifecycle, .idle)
            store.applyFromPlaylistDoubleClick(first)
            XCTAssertEqual(store.applyingSceneProjectID, first.id)

            settings.appliesWallpaperOnSelection = true
            store.selectFromPlaylist(project: second)
            XCTAssertEqual(store.applyingSceneProjectID, second.id)
            try FileManager.default.removeItem(at: first.directoryURL.appendingPathComponent("scene.pkg"))
            store.selectFromPlaylist(project: first)
            XCTAssertEqual(store.selectedProjectID, first.id)
            XCTAssertEqual(store.applyingSceneProjectID, second.id)
        }
    }

    func testApplyLifecycleHelpersExposeOnlyRelevantPayload() {
        XCTAssertNil(WallpaperApplyLifecycle.idle.projectID)
        XCTAssertFalse(WallpaperApplyLifecycle.idle.isLoading)
        XCTAssertFalse(WallpaperApplyLifecycle.idle.isActive)
        XCTAssertNil(WallpaperApplyLifecycle.idle.failureMessage)

        let loading = WallpaperApplyLifecycle.loading(projectID: "wallpaper")
        XCTAssertEqual(loading.projectID, "wallpaper")
        XCTAssertTrue(loading.isLoading)
        XCTAssertFalse(loading.isActive)

        let active = WallpaperApplyLifecycle.active(projectID: "wallpaper")
        XCTAssertTrue(active.isActive)
        XCTAssertFalse(active.isLoading)

        let failed = WallpaperApplyLifecycle.failed(projectID: "wallpaper", message: "broken")
        XCTAssertEqual(failed.projectID, "wallpaper")
        XCTAssertEqual(failed.failureMessage, "broken")
        XCTAssertFalse(failed.isActive)
    }

    @MainActor
    private func makeScene(id: String, under root: URL) throws -> WallpaperProject {
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try createDirectory(directory)
        try writeUTF8("{}", to: directory.appendingPathComponent("project.json"))
        try writeUTF8("PKGV0001", to: directory.appendingPathComponent("scene.pkg"))
        return WallpaperProject(
            id: id,
            directoryURL: directory,
            title: id,
            kind: .scene,
            workshopID: id,
            contentRating: .everyone
        )
    }
}
