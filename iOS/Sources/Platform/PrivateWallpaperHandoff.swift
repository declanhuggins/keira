#if KEIRA_ENABLE_PRIVATE_WALLPAPER_HANDOFF
import UIKit

enum PrivateWallpaperHandoff {
    /// Apple exposes no supported wallpaper-installation API on iOS 27. This
    /// deliberately isolated handoff uses only the undocumented Settings URL;
    /// it never mutates PosterBoard or SpringBoard databases.
    @MainActor
    static func openWallpaperSettings(enabled: Bool) async -> Bool {
        guard enabled, let privateURL = URL(string: "App-prefs:root=Wallpaper") else {
            return false
        }
        return await UIApplication.shared.open(privateURL)
    }
}
#endif
