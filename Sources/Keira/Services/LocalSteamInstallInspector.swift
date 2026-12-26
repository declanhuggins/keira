import Foundation

struct LocalSteamInstallStatus: Equatable, Sendable {
    let appIsInstalled: Bool
    let workshopStateExists: Bool
    let installedWallpaperCount: Int

    var summary: String {
        if installedWallpaperCount > 0 {
            return "Steam has downloaded \(installedWallpaperCount) Wallpaper Engine wallpaper\(installedWallpaperCount == 1 ? "" : "s") on this Mac."
        }
        if appIsInstalled {
            return "Wallpaper Engine's Windows files are installed, but no completed Workshop wallpapers were found yet."
        }
        return "Wallpaper Engine has not been downloaded by Steam on this Mac yet."
    }
}

struct LocalSteamInstallInspector: Sendable {
    private let steamRoot: URL
    private let locator: SteamLibraryLocator

    init(steamRoot: URL? = nil) {
        let root = steamRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
        self.steamRoot = root
        locator = SteamLibraryLocator(defaultSteamRoot: root)
    }

    func inspect() -> LocalSteamInstallStatus {
        let fileManager = FileManager.default
        let contentDirectories = locator.discoverWorkshopContentDirectories()
        var appIsInstalled = fileManager.fileExists(
            atPath: steamRoot.appendingPathComponent("steamapps/appmanifest_431960.acf").path
        )
        var workshopStateExists = fileManager.fileExists(
            atPath: steamRoot.appendingPathComponent("steamapps/workshop/appworkshop_431960.acf").path
        )
        var projectPaths = Set<String>()

        for contentDirectory in contentDirectories {
            let workshopDirectory = contentDirectory.deletingLastPathComponent().deletingLastPathComponent()
            let steamAppsDirectory = workshopDirectory.deletingLastPathComponent()
            let workshopManifestURL = workshopDirectory.appendingPathComponent(
                "appworkshop_431960.acf",
                isDirectory: false
            )
            appIsInstalled = appIsInstalled || fileManager.fileExists(
                atPath: steamAppsDirectory.appendingPathComponent("appmanifest_431960.acf").path
            )
            workshopStateExists = workshopStateExists || fileManager.fileExists(
                atPath: workshopManifestURL.path
            )
            let completedSteamItemIDs: Set<String> = fileManager.fileExists(atPath: workshopManifestURL.path)
                ? (try? SteamWorkshopStateReader().read(manifestURL: workshopManifestURL).completedItemIDs) ?? []
                : []

            guard let children = try? fileManager.contentsOfDirectory(
                at: contentDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for child in children where child.lastPathComponent.allSatisfy(\.isNumber) {
                if !completedSteamItemIDs.contains(child.lastPathComponent) {
                    continue
                }
                let projectURL = child.appendingPathComponent("project.json")
                if fileManager.fileExists(atPath: projectURL.path) {
                    projectPaths.insert(projectURL.standardizedFileURL.path)
                }
            }
        }

        return LocalSteamInstallStatus(
            appIsInstalled: appIsInstalled,
            workshopStateExists: workshopStateExists,
            installedWallpaperCount: projectPaths.count
        )
    }
}
