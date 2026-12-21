import AppKit
import UniformTypeIdentifiers

enum MacApplicationPickerError: Error, LocalizedError {
    case missingBundleIdentifier(URL)

    var errorDescription: String? {
        switch self {
        case .missingBundleIdentifier(let url):
            "\(url.lastPathComponent) does not declare a macOS bundle identifier."
        }
    }
}

/// Narrow AppKit bridge for the application-bundle picker used by Settings.
@MainActor
enum MacApplicationPicker {
    static func chooseBundleIdentifier() throws -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose an application"
        panel.message = "Select the application that should control wallpaper playback."
        panel.prompt = "Choose Application"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.allowedContentTypes = [.applicationBundle]

        guard panel.runModal() == .OK, let applicationURL = panel.url else {
            return nil
        }
        guard let bundleIdentifier = Bundle(url: applicationURL)?.bundleIdentifier else {
            throw MacApplicationPickerError.missingBundleIdentifier(applicationURL)
        }
        return bundleIdentifier
    }

    static func displayName(for bundleIdentifier: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleIdentifier
        ) else {
            return bundleIdentifier
        }

        if let displayName = Bundle(url: url)?.object(
            forInfoDictionaryKey: "CFBundleDisplayName"
        ) as? String, !displayName.isEmpty {
            return displayName
        }
        if let name = Bundle(url: url)?.object(
            forInfoDictionaryKey: "CFBundleName"
        ) as? String, !name.isEmpty {
            return name
        }
        return url.deletingPathExtension().lastPathComponent
    }

    static func icon(for bundleIdentifier: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleIdentifier
        ) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
