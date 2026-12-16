import Foundation

/// Restricts the only remote video sources Keira treats as first-party media.
/// The URLs come from the signed macOS aerial catalog, but the catalog is still
/// parsed as untrusted input and must remain on Apple's HTTPS media endpoint.
enum AppleAerialVideoSourcePolicy {
    private static let supportedExtensions: Set<String> = ["m4v", "mov", "mp4"]

    static func allows(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "sylvan.apple.com",
              components.user == nil,
              components.password == nil,
              components.port == nil || components.port == 443,
              components.fragment == nil,
              url.path.hasPrefix("/itunes-assets/Aerials") || url.path.hasPrefix("/Aerials/"),
              !url.pathComponents.contains(".."),
              supportedExtensions.contains(url.pathExtension.lowercased()) else {
            return false
        }
        return true
    }
}
