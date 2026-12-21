import CryptoKit
import Darwin
import Foundation
import Observation

/// Hints determine which controls to show. They never grant a permission.
struct WebServiceManifest: Sendable, Equatable {
    let key: String
    var lyrics = false
    var artwork = false
    var weather = false
    var fonts: [String] = []
    var images: [String] = []

    static func validEntry(_ entry: URL, root: URL) -> Bool {
        guard entry.isFileURL, root.isFileURL,
            (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
            (try? entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { return false }
        let parent = root.standardizedFileURL.path + "/"
        let path = entry.standardizedFileURL.path
        guard path.hasPrefix(parent) else { return false }
        let resolved = root.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(
            String(path.dropFirst(parent.count)))
        return resolved.path == entry.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func inspect(entry: URL, root: URL) -> Self? {
        guard validEntry(entry, root: root) else { return nil }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        var failed = false
        guard
            let files = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: Array(keys),
                errorHandler: { _, _ in
                    failed = true
                    return false
                })
        else { return nil }
        var sources: [URL] = []
        var remaining = 16 * 1024 * 1024
        for (index, item) in files.enumerated() {
            guard index < 8192, !Task.isCancelled, let file = item as? URL,
                let info = try? file.resourceValues(forKeys: keys), info.isSymbolicLink == false
            else { return nil }
            guard info.isRegularFile == true,
                ["html", "htm", "js", "mjs", "css", "json", "wasm", "svg"].contains(file.pathExtension.lowercased())
            else { continue }
            guard let size = info.fileSize, size <= remaining, sources.count < 512 else { return nil }
            remaining -= size
            sources.append(file)
        }
        guard !failed, sources.contains(where: { $0.standardizedFileURL.path == entry.standardizedFileURL.path }) else {
            return nil
        }
        // Anchor all reads at the granted directory. System aliases such as
        // /var may exist above it, but no component below it may be a link.
        let folder = open(root.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard folder >= 0 else { return nil }
        defer { close(folder) }
        let prefix = root.resolvingSymlinksInPath().path + "/"
        var digest = SHA256()
        digest.update(data: Data(entry.resolvingSymlinksInPath().path.utf8))
        var hints = Self(key: "")
        remaining = 16 * 1024 * 1024
        for file in sources.sorted(by: { $0.path < $1.path }) {
            guard !Task.isCancelled, validEntry(file, root: root) else { return nil }
            let path = file.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { return nil }
            let relative = String(path.dropFirst(prefix.count))
            let descriptor = openat(folder, relative, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard descriptor >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                let data = try? handle.read(upToCount: remaining + 1) ?? Data(),
                data.count == info.st_size, data.count <= remaining
            else { return nil }
            remaining -= data.count
            digest.update(data: Data(SHA256.hash(data: Data(path.utf8))))
            digest.update(data: Data(SHA256.hash(data: data)))
            guard ["html", "htm", "js", "mjs", "css"].contains(file.pathExtension.lowercased()) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            hints.lyrics = hints.lyrics || text.contains("lrclib.net/api")
            hints.artwork = hints.artwork || text.contains("wallpaperRegisterMediaThumbnailListener")
            hints.weather = hints.weather || text.contains("api.open-meteo.com/v1/forecast")
            if text.contains("fonts.googleapis.com") {
                for match in text.matches(
                    of: #/https:\/\/fonts\.googleapis\.com\/css2?\?family=([a-zA-Z0-9+| ]{1,192})/#
                ).prefix(8) {
                    for part in match.1.split(separator: "|") {
                        let name = part.replacingOccurrences(of: "+", with: " ")
                        if hints.fonts.count < 6, !hints.fonts.contains(name), WebServiceRequest.font(name).url != nil {
                            hints.fonts.append(name)
                        }
                    }
                }
            }
            if text.contains("images.unsplash.com") {
                for match in text.matches(of: #/https:\/\/images\.unsplash\.com\/photo-([0-9]{13}-[0-9a-f]{12})/#)
                    .prefix(4)
                {
                    if hints.images.count < 4, !hints.images.contains(String(match.1)) {
                        hints.images.append(String(match.1))
                    }
                }
            }
        }
        guard hints.lyrics || hints.artwork || hints.weather || !hints.images.isEmpty || !hints.fonts.isEmpty else {
            return nil
        }
        return Self(
            key: digest.finalize().map { String(format: "%02x", $0) }.joined(),
            lyrics: hints.lyrics, artwork: hints.artwork, weather: hints.weather, fonts: hints.fonts,
            images: hints.images)
    }
}

struct WebServiceGrant: Codable, Equatable, Sendable {
    var lyrics = false
    var nowPlayingLyrics: Bool?
    var artwork = false
    var weather: WebWeatherLocation?
    var fonts = false
    var images = false
}

@MainActor @Observable
final class WebWallpaperAccess {
    static let shared = WebWallpaperAccess(defaults: .standard)
    private let defaults: UserDefaults
    private static let preference = "web.serviceGrants.v1"
    private var grants: [String: WebServiceGrant]
    @ObservationIgnored private var sessions = NSHashTable<WebWallpaperSession>.weakObjects()
    var lyricStatus: [String: String] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        grants =
            defaults.data(forKey: Self.preference).flatMap {
                try? JSONDecoder().decode([String: WebServiceGrant].self, from: $0)
            } ?? [:]
    }

    func register(_ session: WebWallpaperSession) { sessions.add(session) }

    subscript(key: String) -> WebServiceGrant {
        get { grants[key] ?? WebServiceGrant() }
        set {
            guard self[key] != newValue else { return }
            grants[key] = newValue == WebServiceGrant() ? nil : newValue
            defaults.set(try? JSONEncoder().encode(grants), forKey: Self.preference)
            lyricStatus[key] = nil
            for session in sessions.allObjects where session.manifest.key == key {
                session.accessChanged()
            }
        }
    }
}
