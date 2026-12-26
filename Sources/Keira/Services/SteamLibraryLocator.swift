import Foundation

/// Finds already-downloaded Wallpaper Engine Workshop content in Steam libraries.
public struct SteamLibraryLocator: Sendable {
    public static let wallpaperEngineAppID = "431960"

    private let defaultSteamRoot: URL

    public init(defaultSteamRoot: URL? = nil) {
        self.defaultSteamRoot = defaultSteamRoot
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
    }

    /// Returns existing `steamapps/workshop/content/431960` directories in stable path order.
    ///
    /// Custom roots may be Steam roots, Steam library roots, `steamapps` directories, Workshop
    /// content directories, or the app-specific `431960` directory itself.
    public func discoverWorkshopContentDirectories(customRoots: [URL] = []) -> [URL] {
        let fileManager = FileManager.default
        var rootsToInspect = [defaultSteamRoot] + customRoots
        var inspectedRoots = Set<String>()
        var discoveredDirectories: [String: URL] = [:]
        var nextRootIndex = 0

        while nextRootIndex < rootsToInspect.count {
            let suppliedRoot = rootsToInspect[nextRootIndex]
            nextRootIndex += 1
            let root = canonicalURL(suppliedRoot)
            guard inspectedRoots.insert(root.path).inserted else { continue }

            let workshopDirectory = workshopContentDirectory(for: root)
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: workshopDirectory.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                let canonicalDirectory = canonicalURL(workshopDirectory)
                discoveredDirectories[canonicalDirectory.path] = canonicalDirectory
            }

            guard let libraryFoldersURL = libraryFoldersFile(for: root),
                  let source = try? String(contentsOf: libraryFoldersURL, encoding: .utf8),
                  let parsed = try? VDFParser().parse(source) else {
                continue
            }

            rootsToInspect.append(contentsOf: libraryRoots(from: parsed, relativeTo: root))
        }

        return discoveredDirectories.values.sorted { $0.path < $1.path }
    }

    /// Returns account-specific Wallpaper Engine subscription ledgers, newest
    /// account state first. Steam keeps these under its primary userdata root
    /// even when Workshop payloads live in external library folders.
    public func discoverWorkshopSubscriptionFileURLs() -> [URL] {
        let userdataURL = defaultSteamRoot.appendingPathComponent("userdata", isDirectory: true)
        guard let accountDirectories = try? FileManager.default.contentsOfDirectory(
            at: userdataURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return accountDirectories
            .filter { accountURL in
                !accountURL.lastPathComponent.isEmpty
                    && accountURL.lastPathComponent.allSatisfy(\.isNumber)
                    && (try? accountURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            .map {
                $0.appendingPathComponent(
                    "ugc/\(Self.wallpaperEngineAppID)_subscriptions.vdf",
                    isDirectory: false
                )
            }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { lhs, rhs in
                let leftDate = (try? lhs.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate) ?? .distantPast
                let rightDate = (try? rhs.resourceValues(
                    forKeys: [.contentModificationDateKey]
                ).contentModificationDate) ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return lhs.path < rhs.path
            }
    }

    private func workshopContentDirectory(for root: URL) -> URL {
        switch root.lastPathComponent.lowercased() {
        case Self.wallpaperEngineAppID:
            if root.deletingLastPathComponent().lastPathComponent.lowercased() == "content" {
                return root
            }
            return root
                .appendingPathComponent("steamapps/workshop/content", isDirectory: true)
                .appendingPathComponent(Self.wallpaperEngineAppID, isDirectory: true)
        case "content":
            if root.deletingLastPathComponent().lastPathComponent.lowercased() == "workshop" {
                return root.appendingPathComponent(Self.wallpaperEngineAppID, isDirectory: true)
            }
            return root
                .appendingPathComponent("steamapps/workshop/content", isDirectory: true)
                .appendingPathComponent(Self.wallpaperEngineAppID, isDirectory: true)
        case "workshop":
            if root.deletingLastPathComponent().lastPathComponent.lowercased() == "steamapps" {
                return root
                    .appendingPathComponent("content", isDirectory: true)
                    .appendingPathComponent(Self.wallpaperEngineAppID, isDirectory: true)
            }
            return root
                .appendingPathComponent("steamapps/workshop/content", isDirectory: true)
                .appendingPathComponent(Self.wallpaperEngineAppID, isDirectory: true)
        case "steamapps":
            return root
                .appendingPathComponent("workshop/content", isDirectory: true)
                .appendingPathComponent(Self.wallpaperEngineAppID, isDirectory: true)
        default:
            return root
                .appendingPathComponent("steamapps/workshop/content", isDirectory: true)
                .appendingPathComponent(Self.wallpaperEngineAppID, isDirectory: true)
        }
    }

    private func libraryFoldersFile(for root: URL) -> URL? {
        let steamAppsURL: URL
        switch root.lastPathComponent.lowercased() {
        case "steamapps":
            steamAppsURL = root
        case "workshop":
            guard root.deletingLastPathComponent().lastPathComponent.lowercased() == "steamapps" else {
                return nil
            }
            steamAppsURL = root.deletingLastPathComponent()
        case "content":
            let workshopURL = root.deletingLastPathComponent()
            guard workshopURL.lastPathComponent.lowercased() == "workshop",
                  workshopURL.deletingLastPathComponent().lastPathComponent.lowercased() == "steamapps" else {
                return nil
            }
            steamAppsURL = workshopURL.deletingLastPathComponent()
        case Self.wallpaperEngineAppID:
            let contentURL = root.deletingLastPathComponent()
            let workshopURL = contentURL.deletingLastPathComponent()
            guard contentURL.lastPathComponent.lowercased() == "content",
                  workshopURL.lastPathComponent.lowercased() == "workshop",
                  workshopURL.deletingLastPathComponent().lastPathComponent.lowercased() == "steamapps" else {
                return nil
            }
            steamAppsURL = workshopURL.deletingLastPathComponent()
        default:
            steamAppsURL = root.appendingPathComponent("steamapps", isDirectory: true)
        }

        let fileURL = steamAppsURL.appendingPathComponent("libraryfolders.vdf", isDirectory: false)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
    }

    private func libraryRoots(from document: VDFValue, relativeTo sourceRoot: URL) -> [URL] {
        guard let rootObject = document.objectValue else { return [] }
        let libraryObject = rootObject["libraryfolders"]?.objectValue ?? rootObject

        return libraryObject
            .filter { key, _ in !key.isEmpty && key.allSatisfy(\.isNumber) }
            .compactMap { _, value -> String? in
                value.stringValue ?? value.objectValue?["path"]?.stringValue
            }
            .compactMap { path -> URL? in
                let expandedPath = NSString(string: path).expandingTildeInPath
                guard !expandedPath.isEmpty else { return nil }
                if expandedPath.hasPrefix("/") {
                    return URL(fileURLWithPath: expandedPath, isDirectory: true)
                }
                return sourceRoot.appendingPathComponent(expandedPath, isDirectory: true)
            }
    }

    private func canonicalURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }
}
