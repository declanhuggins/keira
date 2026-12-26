import Foundation

extension WallpaperKind {
    var systemImage: String {
        switch self {
        case .scene: "cube.transparent"
        case .web: "globe"
        case .video: "play.rectangle.fill"
        case .image: "photo.fill"
        case .application: "app.badge"
        case .unknown: "questionmark.folder"
        }
    }

    var isNativelyRenderable: Bool {
        switch self {
        case .scene, .web, .video, .image: true
        case .application, .unknown: false
        }
    }

    var compatibilitySummary: String {
        switch self {
        case .scene:
            "Uses Keira's native Metal Scene runtime."
        case .web:
            "Uses Keira's native Web wallpaper runtime."
        case .video:
            "Uses Keira's hardware-accelerated video runtime."
        case .image:
            "Uses Keira's native image runtime."
        case .application:
            "Legacy executable wallpapers are no longer part of Wallpaper Engine's supported wallpaper types."
        case .unknown:
            "Keira could not identify a safe renderer for this project."
        }
    }
}

extension WallpaperProject {
    var compatibilitySummary: String {
        return kind.compatibilitySummary
    }

    /// Package selected by the Scene entry in project.json. Most projects use
    /// scene.json/scene.pkg, while valid exporters such as GIF Scene use a
    /// different basename (for example gifscene.json/gifscene.pkg).
    var scenePackageURL: URL? {
        guard kind == .scene else { return nil }
        guard let entryURL else {
            return directoryURL.appendingPathComponent("scene.pkg", isDirectory: false)
        }
        if entryURL.pathExtension.lowercased() == "pkg" { return entryURL }
        guard entryURL.pathExtension.lowercased() == "json" else { return nil }
        return entryURL.deletingPathExtension().appendingPathExtension("pkg")
    }

    var sceneEntryPath: String? {
        guard kind == .scene else { return nil }
        guard let entryURL else { return "scene.json" }
        let jsonURL = entryURL.pathExtension.lowercased() == "pkg"
            ? entryURL.deletingPathExtension().appendingPathExtension("json") : entryURL
        let directoryComponents = directoryURL.standardizedFileURL.pathComponents
        let entryComponents = jsonURL.standardizedFileURL.pathComponents
        guard entryComponents.starts(with: directoryComponents),
              entryComponents.count > directoryComponents.count else {
            return nil
        }
        return entryComponents
            .dropFirst(directoryComponents.count)
            .joined(separator: "/")
    }

    public var canApply: Bool {
        guard kind.isNativelyRenderable else { return false }

        if kind == .scene {
            guard isSafeRegularFile(directoryURL.appendingPathComponent("project.json")),
                  let package = scenePackageURL, let path = sceneEntryPath,
                  path.lowercased() != "project.json" else { return false }
            var info = stat()
            if lstat(package.path, &info) == 0 || errno != ENOENT {
                return isSafeRegularFile(package)
            }
            return entryURL?.pathExtension.lowercased() != "pkg" &&
                isSafeRegularFile(directoryURL.appendingPathComponent(path))
        }

        guard let entryURL else { return false }
        if kind == .video, AppleAerialVideoSourcePolicy.allows(entryURL) {
            return true
        }
        if kind == .image, AppleDesktopPictureSourcePolicy.allows(entryURL),
           id.hasPrefix("macos-picture:") {
            return true
        }
        return isSafeRegularFile(entryURL)
    }

    var displaySize: String? {
        guard let fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    private func isSafeRegularFile(_ url: URL) -> Bool {
        // A catalog URL can outlive its file. Recheck both removal and
        // replacement by a symlink, even within the same run-loop turn.
        var current = url
        current.removeAllCachedResourceValues()
        guard let values = try? current.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private func isSafeDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
