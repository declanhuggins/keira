import Foundation
import XCTest
@testable import KEIRA

@MainActor
final class WorkshopAcquisitionTests: XCTestCase {
    private func listing(_ id: String = "123456789") throws -> SteamWorkshopItem {
        let json = """
        {"response":{"publishedfiledetails":[{"result":1,"publishedfileid":"\(id)",
        "consumer_app_id":431960,"tags":[{"tag":"Scene"},{"tag":"Everyone"}]}]}}
        """
        return try SteamWorkshopAPIClient.decodeDetails(data: Data(json.utf8))
    }

    private func withInstalledScene(_ check: (WallpaperStore, SteamWorkshopItem) throws -> Void) async throws {
        try await withTemporaryDirectory { root in
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = UserSettings(defaults: defaults)
            settings.automaticallyRefresh = false
            settings.enablesExperimentalSceneRuntime = true
            settings.appliesWallpaperOnSelection = true
            let item = try listing()
            let library = root.appendingPathComponent("library")
            let dir = library.appendingPathComponent(item.id)
            try writeJSON(["type":"scene","title":"Test","file":"scene.json","contentrating":"Everyone"],
                          to: dir.appendingPathComponent("project.json"))
            try writeUTF8("PKGV0001", to: dir.appendingPathComponent("scene.pkg"))
            settings.addLibraryRoot(library)
            let store = WallpaperStore(
                settings: settings, startsAutomatically: false,
                propertyPersistence: .init(fileURL: root.appendingPathComponent("values.json")),
                presentationPersistence: .init(fileURL: root.appendingPathComponent("presentation.json")),
                applicationRulesPersistence: .init(fileURL: root.appendingPathComponent("rules.json")),
                favoritesPersistence: .init(fileURL: root.appendingPathComponent("favorites.json")),
                hiddenPersistence: .init(fileURL: root.appendingPathComponent("hidden.json")),
                playlistPersistence: .init(fileURL: root.appendingPathComponent("playlists.json")),
                discoverInstalledLibraries: false, macOSWallpaperDiscoverer: { [] }
            )
            defer { store.clearWallpaper() }
            await store.refreshAndWait()
            XCTAssertNotNil(store.installedProject(for: item))
            try check(store, item)
        }
    }

    func testDownloadAndConfirmedSubscriptionUseInstantApplyWithoutChangingSelection() async throws {
        for subscribed in [false, true] {
            try await withInstalledScene { store, item in
                let before = store.selectedProjectID
                let flow = store.workshopAcquisition
                if subscribed {
                    let request = flow.begin(item, instant: true, subscribed: true)
                    flow.subscribed(request, library: store, revision: 0)
                } else {
                    flow.download(item, library: store)
                    flow.complete(try XCTUnwrap(flow.transfer), library: store)
                }
                XCTAssertEqual(store.applyLifecycle, .loading(projectID: item.id))
                XCTAssertEqual(store.selectedProjectID, before)
            }
        }
    }

    func testInstantMustBeEnabledAtRequestAndCompletionAndRespectStop() async throws {
        try await withInstalledScene { store, item in
            let flow = store.workshopAcquisition
            flow.complete(flow.begin(item, instant: false, subscribed: false), library: store)
            XCTAssertEqual(store.applyLifecycle, .idle)
            let request = flow.begin(item, instant: true, subscribed: true)
            store.settings.appliesWallpaperOnSelection = false
            flow.complete(request, library: store)
            XCTAssertEqual(store.applyLifecycle, .idle)
            store.settings.appliesWallpaperOnSelection = true
            let stopped = flow.begin(item, instant: true, subscribed: true)
            store.clearWallpaper()
            flow.complete(stopped, library: store)
            XCTAssertEqual(store.applyLifecycle, .idle)
        }
    }

    func testStaleUnsubscribedAndHiddenProjectsCannotAutoApply() async throws {
        try await withInstalledScene { store, item in
            let flow = store.workshopAcquisition
            let old = flow.begin(item, instant: true, subscribed: true)
            let next = flow.begin(item, instant: true, subscribed: true)
            flow.complete(old, library: store)
            XCTAssertEqual(store.applyLifecycle, .idle)
            flow.invalidate(itemID: item.id)
            flow.complete(next, library: store)
            XCTAssertEqual(store.applyLifecycle, .idle)
            let hidden = flow.begin(item, instant: true, subscribed: false)
            store.setHidden(true, for: try XCTUnwrap(store.installedProject(for: item)))
            flow.complete(hidden, library: store)
            XCTAssertEqual(store.applyLifecycle, .idle)
        }
    }

    func testSteamDownloadRequiresCompleteLedgerAndSafeProject() async throws {
        try withTemporaryDirectory { root in
            let id = "123456789"
            let content = root.appendingPathComponent("steamapps/workshop/content/431960")
            let manifest = root.appendingPathComponent("steamapps/workshop/appworkshop_431960.acf")
            let dir = content.appendingPathComponent(id)
            let scanner = LibraryScanner()
            try writeUTF8("{}", to: dir.appendingPathComponent("project.json"))
            XCTAssertFalse(scanner.hasCompletedWorkshopItem(id, in: [content]))
            func updateLedger(_ latest: String) throws {
                try writeUTF8("""
                "AppWorkshop" {
                  "appid" "431960"
                  "WorkshopItemsInstalled" { "\(id)" { "manifest" "42" } }
                  "WorkshopItemDetails" { "\(id)" { "latest_manifest" "\(latest)" } }
                }
                """, to: manifest)
            }
            try updateLedger("43")
            XCTAssertFalse(scanner.hasCompletedWorkshopItem(id, in: [content]))
            try updateLedger("42")
            XCTAssertTrue(scanner.hasCompletedWorkshopItem(id, in: [content]))
            XCTAssertFalse(scanner.hasCompletedWorkshopItem("../123456789", in: [content]))
            try FileManager.default.removeItem(at: dir.appendingPathComponent("project.json"))
            try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("project.json"), withDestinationURL: manifest)
            XCTAssertFalse(scanner.hasCompletedWorkshopItem(id, in: [content]))
        }
    }
}
