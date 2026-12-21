import CryptoKit
import Foundation

/// A disposable snapshot for the local library only. Never store searches,
/// descriptions or the original titles alongside the translations.
actor WallpaperTitleCache {
    static let library = WallpaperTitleCache(directory: KeiraFileSystemPaths.current.cachesRoot)
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("TranslatedTitles-v1.json") }
    private let limit = 4 * 1024 * 1024

    init(directory: URL) { self.directory = directory.standardizedFileURL }

    private struct Snapshot: Codable {
        let configuration: WallpaperTitleIndex.Configuration
        let entries: [String: String]
    }

    private func key(_ title: String) -> String {
        Data(SHA256.hash(data: Data(title.utf8))).base64EncodedString()
    }

    private var safeDirectory: Bool {
        directory.resolvingSymlinksInPath().path == directory.path
    }

    func restore(_ titles: [String], configuration: WallpaperTitleIndex.Configuration) -> [String: String] {
        guard !Task.isCancelled, safeDirectory else { return [:] }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return [:] }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit,
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.configuration == configuration else { return [:] }
        var restored = [String: String]()
        for title in titles {
            if Task.isCancelled { return [:] }
            if let value = snapshot.entries[key(title)], !value.isEmpty, value.utf8.count <= 16384,
               value != title { restored[title] = value }
        }
        return restored
    }

    func save(_ translations: [String: String], configuration: WallpaperTitleIndex.Configuration) {
        guard !Task.isCancelled, safeDirectory else { return }
        var entries = [String: String]()
        var bytes = 0
        for (title, translation) in translations {
            bytes += 52 + translation.utf8.count
            if bytes > limit || entries.count >= 20000 { break }
            entries[key(title)] = translation
        }
        let snapshot = Snapshot(configuration: configuration, entries: entries)
        guard let data = try? JSONEncoder().encode(snapshot), data.count <= limit, !Task.isCancelled else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard safeDirectory else { return }
            let temporary = directory.appendingPathComponent(UUID().uuidString)
            guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                                  attributes: [.posixPermissions: 0o600]) else { return }
            defer { unlink(temporary.path) }
            if !Task.isCancelled { rename(temporary.path, file.path) }
        } catch { /* The index also works entirely in memory. */ }
    }

    func clear() {
        if safeDirectory { unlink(file.path) }
    }
}
