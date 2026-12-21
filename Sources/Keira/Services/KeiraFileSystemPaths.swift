import Foundation
import CoreFoundation

/// Canonical Keira-owned filesystem locations.
struct KeiraFileSystemPaths: Sendable {
    static let current = KeiraFileSystemPaths()

    let homeDirectory: URL

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.homeDirectory = homeDirectory.standardizedFileURL
    }

    // Preserve existing stores on case-sensitive volumes without splitting data.
    private func directory(in parent: String) -> URL {
        let root = homeDirectory.appendingPathComponent(parent, isDirectory: true)
        let preferred = root.appendingPathComponent("Keira", isDirectory: true)
        let legacy = root.appendingPathComponent("KEIRA", isDirectory: true)
        let manager = FileManager.default
        if !manager.fileExists(atPath: preferred.path), manager.fileExists(atPath: legacy.path) {
            return legacy
        }
        return preferred
    }

    var applicationSupportRoot: URL {
        directory(in: "Library/Application Support")
    }

    var cachesRoot: URL {
        directory(in: "Library/Caches")
    }

    var logsRoot: URL {
        directory(in: "Library/Logs")
    }

    var installedScreenSaverURL: URL {
        let directory = homeDirectory.appendingPathComponent("Library/Screen Savers", isDirectory: true)
        // macOS stores the selected module's absolute path, including its casing.
        let installed = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let name = installed.contains("KEIRA.saver") && !installed.contains("Keira.saver")
            ? "KEIRA.saver" : "Keira.saver"
        return directory.appendingPathComponent(name, isDirectory: true)
    }

    var importedWallpapersRoot: URL {
        applicationSupportRoot.appendingPathComponent("ImportedWallpapers", isDirectory: true)
    }

    var workshopRoot: URL {
        applicationSupportRoot
            .appendingPathComponent("Workshop", isDirectory: true)
            .appendingPathComponent(SteamLibraryLocator.wallpaperEngineAppID, isDirectory: true)
    }

    var sceneRuntimeDirectory: URL {
        applicationSupportRoot.appendingPathComponent("SceneRuntime", isDirectory: true)
    }

    var sceneStatusDirectory: URL {
        cachesRoot.appendingPathComponent("SceneRuntime", isDirectory: true)
    }

    var sceneLogURL: URL {
        logsRoot.appendingPathComponent("scene-runtime.log", isDirectory: false)
    }

    /// Isolated logs for individual Scene-provider launches. The legacy
    /// `scene-runtime.log` path remains readable for older installations, but
    /// new providers never share an output file across displays or launches.
    var sceneRuntimeLogsDirectory: URL {
        logsRoot.appendingPathComponent("SceneRuntime", isDirectory: true)
    }

    func sceneRuntimeLogURL(launchIdentifier: String) -> URL {
        sceneRuntimeLogsDirectory.appendingPathComponent(
            "scene-runtime-\(launchIdentifier).log",
            isDirectory: false
        )
    }

    var screenSaverHandoffURL: URL {
        applicationSupportRoot
            .appendingPathComponent("ScreenSaver", isDirectory: true)
            .appendingPathComponent("active-wallpaper.json", isDirectory: false)
    }

    /// Static frames owned by Keira for macOS surfaces that cannot host the
    /// live desktop renderer (the system wallpaper and secure Lock Screen).
    var systemWallpaperSnapshotsDirectory: URL {
        cachesRoot.appendingPathComponent("SystemWallpaper", isDirectory: true)
    }

    /// The updater requests one registration check and an in-place refresh.
    /// WallpaperAgent may create the selected surface much later.
    var nativeProviderUpdateRecoveryMarkerURL: URL {
        applicationSupportRoot.appendingPathComponent(
            "native-provider-update-recovery-pending",
            isDirectory: false
        )
    }

    /// Full-resolution Apple Aerial movies fetched on demand for the public
    /// screen saver and native Lock Screen extension. Library discovery never
    /// downloads these large assets; selecting one is the acquisition boundary.
    var appleAerialVideoCacheDirectory: URL {
        cachesRoot.appendingPathComponent("AppleAerials", isDirectory: true)
    }

    /// Full-resolution macOS Pictures materialized from Apple's MobileAsset
    /// catalog only after the user selects one.
    var appleDesktopPictureCacheDirectory: URL {
        cachesRoot.appendingPathComponent("AppleDesktopPictures", isDirectory: true)
    }

}

enum KeiraScreenSaverSelection {
    static let screenSaverProviderIdentifier = "com.apple.wallpaper.choice.screen-saver"

    static func currentPath() -> String? {
        if let storeValue = currentWallpaperStore(),
           let path = selectedPaths(inWallpaperStore: storeValue).first {
            return path
        }
        return legacyCurrentPath()
    }

    static func isSelected(_ url: URL) -> Bool {
        isSelected(
            url,
            wallpaperStoreValue: currentWallpaperStore(),
            legacyPath: legacyCurrentPath()
        )
    }

    static func isSelected(
        _ url: URL,
        wallpaperStoreValue: Any?,
        legacyPath: String?
    ) -> Bool {
        let expectedPath = url.standardizedFileURL.path
        if let wallpaperStoreValue, !currentOrRootIdleChoices(wallpaperStoreValue).isEmpty {
            return selectedPaths(inWallpaperStore: wallpaperStoreValue).contains(expectedPath)
        }
        guard let legacyPath else { return false }
        return normalizedFilePath(legacyPath) == expectedPath
    }

    private static func legacyCurrentPath() -> String? {
        guard let value = CFPreferencesCopyValue(
            "moduleDict" as CFString,
            "com.apple.screensaver" as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        ),
              let dictionary = value as? [String: Any] else {
            return nil
        }
        return dictionary["path"] as? String
    }

    private static func currentWallpaperStore() -> Any? {
        let storeURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/com.apple.wallpaper/Store/Index.plist"
            )
        guard let data = try? Data(contentsOf: storeURL) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil)
    }

    static func selectedPaths(inWallpaperStore value: Any) -> Set<String> {
        Set(currentOrRootIdleChoices(value).compactMap { choice in
            guard choice["Provider"] as? String == screenSaverProviderIdentifier else {
                return nil
            }
            if let configuration = choice["Configuration"] as? Data,
               let plist = try? PropertyListSerialization.propertyList(
                   from: configuration,
                   format: nil
               ),
               let root = plist as? [String: Any],
               let module = root["module"] as? [String: Any],
               let relative = module["relative"] as? String {
                return normalizedFilePath(relative)
            }
            if let files = choice["Files"] as? [[String: Any]],
               let relative = files.compactMap({ $0["relative"] as? String }).first {
                return normalizedFilePath(relative)
            }
            return nil
        })
    }

    private static func currentOrRootIdleChoices(_ value: Any) -> [[String: Any]] {
        guard let root = value as? [String: Any] else { return [] }
        var records: [[String: Any]] = []

        if let systemDefault = root["SystemDefault"] as? [String: Any] {
            records.append(systemDefault)
        }
        if let allSpacesAndDisplays = root["AllSpacesAndDisplays"] as? [String: Any] {
            records.append(allSpacesAndDisplays)
        }
        if let displays = root["Displays"] as? [String: Any] {
            records.append(contentsOf: displays.values.compactMap { $0 as? [String: Any] })
        }
        if let currentSpace = (root["Spaces"] as? [String: Any])?[""] as? [String: Any] {
            if let defaultRecord = currentSpace["Default"] as? [String: Any] {
                records.append(defaultRecord)
            }
            if let displays = currentSpace["Displays"] as? [String: Any] {
                records.append(contentsOf: displays.values.compactMap { $0 as? [String: Any] })
            }
        }

        return records.flatMap { record -> [[String: Any]] in
            guard let idle = record["Idle"] as? [String: Any],
                  let content = idle["Content"] as? [String: Any],
                  let choices = content["Choices"] as? [[String: Any]]
            else { return [] }
            return choices
        }
    }

    private static func normalizedFilePath(_ value: String) -> String {
        if let url = URL(string: value), url.isFileURL {
            return url.standardizedFileURL.path
        }
        return URL(fileURLWithPath: value).standardizedFileURL.path
    }
}
