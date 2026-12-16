import AppKit
import XCTest
@testable import KEIRA

final class WallpaperStartupRestoreTests: XCTestCase {
    @MainActor
    func testRemovedMacOSScreensaverIsNotRestoredAtLaunch() async throws {
        try await withTemporaryDirectory { root in
            let suiteName = "KEIRA.StartupRestoreTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let settings = UserSettings(defaults: defaults)
            settings.syncSystemWallpaper = false
            settings.syncScreenSaver = false
            settings.lastAppliedProjectID = "macos-screensaver:com.apple.hello"
            settings.lastAppliedDirectoryPath = "/System/Library/ExtensionKit/Extensions/Hello.appex"

            var windows: [NSWindow] = []
            let store = makeStore(
                root: root, settings: settings, defaults: defaults,
                presentWindow: { windows.append($0) },
                macOSWallpaperDiscoverer: { [] },
                startupProjectLoader: { _ in
                    XCTFail("removed macOS screen savers must not be parsed at launch")
                    throw CocoaError(.fileNoSuchFile)
                }
            )
            defer { store.clearWallpaper() }

            await store.refreshAndWait()

            XCTAssertNil(settings.lastAppliedProjectID)
            XCTAssertNil(settings.lastAppliedDirectoryPath)
            XCTAssertNil(store.appliedProjectID)
            XCTAssertTrue(windows.isEmpty)
        }
    }

    @MainActor
    func testPersistedWallpaperReachesApplyWhileFullScanIsBlocked() async throws {
        try await withTemporaryDirectory { root in
            let projectDirectory = root.appendingPathComponent("startup-scene", isDirectory: true)
            try createDirectory(projectDirectory)
            try writeJSON(
                [
                    "title": "Startup Scene",
                    "type": "scene",
                    "file": "scene.json",
                    "contentrating": "Everyone",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try writeUTF8("PKGV0001", to: projectDirectory.appendingPathComponent("scene.pkg"))

            let suiteName = "KEIRA.StartupRestoreTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let settings = UserSettings(defaults: defaults)
            settings.syncSystemWallpaper = false
            settings.syncScreenSaver = false
            settings.lastAppliedDirectoryPath = projectDirectory.path
            settings.addLibraryRoot(projectDirectory)

            let events = LockedStartupEvents()
            let scanner = LibraryScanner(projectLoader: { directory in
                let delaysThisParse = events.beginFullScanDelayIfNeeded()
                if delaysThisParse {
                    Thread.sleep(forTimeInterval: 0.5)
                }
                let project = try ProjectParser().parse(directoryURL: directory)
                if delaysThisParse {
                    events.append(.fullScanFinished)
                }
                return project
            })

            var windows: [NSWindow] = []
            let store = makeStore(
                root: root, settings: settings, defaults: defaults,
                presentWindow: { windows.append($0) },
                scanner: scanner,
                startupProjectLoader: { directory in
                    let project = try ProjectParser().parse(
                        directoryURL: directory,
                        mode: .playbackBootstrap
                    )
                    events.append(.startupParseFinished)
                    return project
                }
            )
            defer { store.clearWallpaper() }

            for _ in 0 ..< 100 where
                store.applyLifecycle.projectID == nil || !events.contains(.fullScanStarted)
            {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(events.contains(.startupParseFinished))
            XCTAssertTrue(events.contains(.fullScanStarted))
            XCTAssertFalse(events.contains(.fullScanFinished))
            XCTAssertEqual(store.applyLifecycle.projectID, projectDirectory.path)
            XCTAssertEqual(store.selectedProjectID, projectDirectory.path)
            XCTAssertEqual(store.selectedProjectIDs, [projectDirectory.path])
            XCTAssertTrue(store.isRefreshing)
            XCTAssertEqual(settings.lastAppliedProjectID, projectDirectory.path)

            await store.refreshAndWait()
            XCTAssertTrue(events.contains(.fullScanFinished))
            XCTAssertEqual(store.selectedProjectID, projectDirectory.path)
            XCTAssertEqual(store.selectedProjectIDs, [projectDirectory.path])
            XCTAssertEqual(store.selectedProject?.directoryURL.path, projectDirectory.path)
            XCTAssertTrue(windows.allSatisfy { !$0.isVisible })
        }
    }

    @MainActor
    func testMacOSWallpaperRestoresExactStableIDWhenProjectsShareDirectory() async throws {
        try await withTemporaryDirectory { root in
            let firstURL = root.appendingPathComponent("first.png")
            let selectedURL = root.appendingPathComponent("selected.png")
            let png = try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            ))
            try png.write(to: firstURL)
            try png.write(to: selectedURL)
            let projects = [
                WallpaperProject(
                    id: "macos:first",
                    directoryURL: root,
                    title: "First",
                    kind: .image,
                    entryURL: firstURL,
                    previewURL: firstURL,
                    contentRating: .everyone,
                    sourceHint: .macOS
                ),
                WallpaperProject(
                    id: "macos:selected",
                    directoryURL: root,
                    title: "Selected",
                    kind: .image,
                    entryURL: selectedURL,
                    previewURL: selectedURL,
                    contentRating: .everyone,
                    sourceHint: .macOS
                ),
            ]

            let suiteName = "KEIRA.StartupRestoreTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let settings = UserSettings(defaults: defaults)
            settings.syncSystemWallpaper = false
            settings.syncScreenSaver = false
            settings.lastAppliedProjectID = "macos:selected"
            settings.lastAppliedDirectoryPath = root.path

            var windows: [NSWindow] = []
            let store = makeStore(
                root: root, settings: settings, defaults: defaults,
                presentWindow: { windows.append($0) },
                macOSWallpaperDiscoverer: { projects },
                startupProjectLoader: { _ in
                    XCTFail("macOS catalog restore must not parse project.json")
                    throw CocoaError(.fileNoSuchFile)
                }
            )
            defer { store.clearWallpaper() }

            await store.refreshAndWait()

            XCTAssertEqual(store.selectedProjectID, "macos:selected")
            XCTAssertEqual(store.appliedProjectID, "macos:selected")
            XCTAssertEqual(store.selectedProject?.entryURL, selectedURL)
            if !NSScreen.screens.isEmpty {
                XCTAssertFalse(windows.isEmpty, "The fixture must still exercise real desktop window creation")
            }
            XCTAssertTrue(windows.allSatisfy { !$0.isVisible }, "XCTest must never cover the user's desktop")
        }
    }

    // Exercise real window creation and layout, without ever ordering the
    // fixture above the user's desktop or starting their library at launch.
    @MainActor
    private func makeStore(
        root: URL, settings: UserSettings, defaults: UserDefaults,
        presentWindow: @escaping @MainActor (NSWindow) -> Void,
        scanner: LibraryScanner = LibraryScanner(),
        macOSWallpaperDiscoverer: @escaping @Sendable () -> [WallpaperProject] = { [] },
        startupProjectLoader: @escaping @Sendable (URL) throws -> WallpaperProject
    ) -> WallpaperStore {
        settings.allowsInteraction = false
        settings.automaticallyRefresh = false
        return WallpaperStore(
            settings: settings,
            screenSaverHandoff: ScreenSaverHandoffWriter(fileURL: root.appendingPathComponent("saver")),
            desktopController: DesktopWindowController(presentWindow: presentWindow),
            cacheNetworkPreferences: CacheNetworkPreferences(defaults: defaults),
            propertyPersistence: .init(fileURL: root.appendingPathComponent("properties.json")),
            presentationPersistence: .init(fileURL: root.appendingPathComponent("presentation.json")),
            applicationRulesPersistence: .init(fileURL: root.appendingPathComponent("rules.json")),
            favoritesPersistence: .init(fileURL: root.appendingPathComponent("favorites.json")),
            hiddenPersistence: .init(fileURL: root.appendingPathComponent("hidden.json")),
            playlistPersistence: .init(fileURL: root.appendingPathComponent("playlists.json")),
            scanner: scanner,
            discoverInstalledLibraries: false,
            macOSWallpaperDiscoverer: macOSWallpaperDiscoverer,
            startupProjectLoader: startupProjectLoader,
            startupReadiness: {}
        )
    }
}

private enum StartupEvent: Sendable {
    case startupParseFinished
    case fullScanStarted
    case fullScanFinished
}

private final class LockedStartupEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [StartupEvent] = []
    private var didBeginFullScanDelay = false

    func beginFullScanDelayIfNeeded() -> Bool {
        lock.withLock {
            guard !didBeginFullScanDelay else { return false }
            didBeginFullScanDelay = true
            events.append(.fullScanStarted)
            return true
        }
    }

    func append(_ event: StartupEvent) {
        lock.withLock { events.append(event) }
    }

    func contains(_ event: StartupEvent) -> Bool {
        lock.withLock { events.contains(event) }
    }
}
