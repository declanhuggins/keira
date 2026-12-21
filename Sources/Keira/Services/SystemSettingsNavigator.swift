import AppKit

@MainActor
enum SystemSettingsNavigator {
    static let wallpaperURLs = [
        URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"),
        URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension"),
        URL(string: "settings-navigation://com.apple.Settings.Wallpaper"),
    ].compactMap { $0 }

    static let screenSaverURLs = [
        URL(string: "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension"),
        URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"),
        URL(string: "settings-navigation://com.apple.Settings.Wallpaper"),
    ].compactMap { $0 }

    static let displayURLs = [
        URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension"),
        URL(string: "x-apple.systempreferences:com.apple.preference.displays"),
        URL(string: "settings-navigation://com.apple.Settings.Displays"),
    ].compactMap { $0 }

    @discardableResult
    static func openWallpaperSettings() -> Bool {
        openFirstAvailableURL(wallpaperURLs)
    }

    /// System Settings caches third-party wallpaper providers for the life of
    /// its process. An explicit Repair action may normally terminate Settings
    /// and reopen the pane so a freshly registered extension becomes visible.
    @discardableResult
    static func refreshAndOpenWallpaperSettings() async -> Bool {
        let settingsApps = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.systempreferences"
        )
        for application in settingsApps where !application.isTerminated {
            _ = application.terminate()
        }
        for _ in 0..<30 where settingsApps.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Launch Services can briefly return kLSApplicationNotFoundErr (-600)
        // while the old Settings process is finishing. Retry instead of
        // reporting a successful repair while leaving the picker closed.
        for attempt in 0..<20 {
            if openWallpaperSettings() {
                return true
            }
            if attempt < 19 {
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        return false
    }

    @discardableResult
    static func openScreenSaverSettings() -> Bool {
        openFirstAvailableURL(screenSaverURLs)
    }

    @discardableResult
    static func openDisplaySettings() -> Bool {
        openFirstAvailableURL(displayURLs)
    }

    private static func openFirstAvailableURL(_ urls: [URL]) -> Bool {
        for url in urls where NSWorkspace.shared.open(url) {
            return true
        }
        return NSWorkspace.shared.open(
            URL(fileURLWithPath: "/System/Applications/System Settings.app", isDirectory: true)
        )
    }
}
