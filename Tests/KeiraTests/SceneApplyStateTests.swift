import Foundation
import XCTest
@testable import Keira

final class SceneApplyStateTests: XCTestCase {
    @MainActor
    func testSceneDefaultsEnableScriptsAndAudioWithoutSharingMediaAndRespectOptOut() throws {
        let suite = "Keira.PlaybackDefaults.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = UserSettings(defaults: defaults)
        XCTAssertTrue(settings.enablesExperimentalSceneRuntime)
        XCTAssertTrue(settings.allowsSceneScripts)
        XCTAssertTrue(settings.allowsSceneAudioResponse)
        XCTAssertFalse(settings.allowsSceneMediaIntegration)
        settings.allowsSceneScripts = false
        settings.allowsSceneAudioResponse = false
        settings.enablesExperimentalSceneRuntime = false
        let reloaded = UserSettings(defaults: defaults)
        XCTAssertFalse(reloaded.enablesExperimentalSceneRuntime)
        XCTAssertFalse(reloaded.allowsSceneScripts)
        XCTAssertFalse(reloaded.allowsSceneAudioResponse)
    }

    @MainActor
    func testSecondarySceneRestartsOnPermissionChangeAndCannotStartAfterDisable() async throws {
        try await withTemporaryDirectory { root in
            let suite = "Keira.DisplayScenePermissions.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = UserSettings(defaults: defaults)
            settings.includesMacOSWallpapers = true
            settings.appliesWallpaperOnSelection = false
            settings.allowsSceneScripts = true
            settings.allowsSceneAudioResponse = true
            let scene = try makeScene(id: "secondary", under: root)
            let store = WallpaperStore(
                settings: settings, startsAutomatically: false,
                propertyPersistence: WallpaperPropertyPersistence(fileURL: root.appendingPathComponent("values.json")),
                applicationRulesPersistence: ApplicationRulesPersistence(fileURL: root.appendingPathComponent("rules.json")),
                favoritesPersistence: WallpaperFavoritesPersistence(fileURL: root.appendingPathComponent("favorites.json")),
                hiddenPersistence: WallpaperHiddenPersistence(fileURL: root.appendingPathComponent("hidden.json")),
                playlistPersistence: PlaylistPersistence(fileURL: root.appendingPathComponent("collections.json")),
                discoverInstalledLibraries: false, macOSWallpaperDiscoverer: { [scene] }
            )
            await store.refreshAndWait()
            store.select(project: scene)
            store.assignSelectedWallpaper(to: "secondary")
            let original = try XCTUnwrap(store.displayApplyTasks["secondary"])
            let unrelated = Task { @MainActor in }
            store.displayApplyTasks["image"] = unrelated
            defer { store.cancelDisplayTasks() }

            settings.allowsSceneScripts = false
            store.sceneRendererSettingDidChange()
            XCTAssertTrue(original.isCancelled)
            let replacement = try XCTUnwrap(store.displayApplyTasks["secondary"])
            XCTAssertFalse(replacement.isCancelled)
            settings.allowsSceneAudioResponse = false
            store.sceneRendererSettingDidChange()
            XCTAssertTrue(replacement.isCancelled)
            let latest = try XCTUnwrap(store.displayApplyTasks["secondary"])

            settings.enablesExperimentalSceneRuntime = false
            store.sceneRuntimeEnabledDidChange()
            XCTAssertTrue(latest.isCancelled)
            XCTAssertNil(store.displayApplyTasks["secondary"])
            XCTAssertFalse(unrelated.isCancelled)
            await latest.value
            XCTAssertFalse(store.sceneRuntime.isRunning)
        }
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
