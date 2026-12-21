import Foundation

/// Restricts MobileAsset packages accepted from macOS's signed DesktopPicture
/// catalog. The catalog is system-owned, but its strings are still validated
/// before Keira treats one as a selectable remote image.
enum AppleDesktopPictureSourcePolicy {
    static func allows(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "updates.cdn-apple.com",
              components.user == nil,
              components.password == nil,
              components.port == nil || components.port == 443,
              components.query == nil,
              components.fragment == nil,
              url.path.contains("/mobileassets/"),
              url.pathExtension.lowercased() == "zip",
              !url.pathComponents.contains("..") else { return false }
        return true
    }
}
