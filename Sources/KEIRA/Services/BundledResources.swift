import Foundation

enum BundledResources {
    static var demoWallpaperDirectory: URL? {
        let packagedBundle = Bundle.main.resourceURL?
            .appendingPathComponent("KEIRA_KEIRA.bundle", isDirectory: true)
        let candidates = [
            packagedBundle?.appendingPathComponent("Resources/DemoWallpaper", isDirectory: true),
            Bundle.main.resourceURL?.appendingPathComponent("DemoWallpaper", isDirectory: true),
            Bundle.module.resourceURL?.appendingPathComponent(
                "Resources/DemoWallpaper",
                isDirectory: true
            ),
            Bundle.module.resourceURL?.appendingPathComponent("DemoWallpaper", isDirectory: true),
        ].compactMap { $0 }

        return candidates.first { candidate in
            FileManager.default.fileExists(
                atPath: candidate.appendingPathComponent("project.json").path
            )
        }
    }
}
