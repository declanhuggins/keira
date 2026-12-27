import Foundation
import Observation

/// Store Steam versions outside the untrusted project. A manually imported
/// manifest must never be able to make Keira send arbitrary IDs to Steam.
struct WorkshopReceipt: Codable, Sendable {
    let id: String
    let versions: [String: Date]
    private var directoryNumber: UInt64?

    init?(item: SteamWorkshopItem, dependency: SteamWorkshopItem?) {
        let sources = [item, dependency].compactMap { $0 }
        var dates = [String: Date]()
        for source in sources where WorkshopDownload.supports(source) {
            if let date = source.updatedAt { dates[source.id] = date }
        }
        guard !dates.isEmpty else { return nil }
        id = item.id
        versions = dates
    }

    private static func location(_ id: String, paths: KeiraFileSystemPaths) -> URL {
        paths.applicationSupportRoot.appendingPathComponent("WorkshopReceipts/\(id).json")
    }

    private static func number(_ directory: URL) throws -> UInt64 {
        guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().path else {
            throw WorkshopDownloadError.invalid
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              let number = attrs[.systemFileNumber] as? NSNumber else { throw WorkshopDownloadError.invalid }
        return number.uint64Value
    }

    func save(for directory: URL, paths: KeiraFileSystemPaths) throws {
        guard WorkshopLinks(id) != nil, directory.lastPathComponent == id else { throw WorkshopDownloadError.invalid }
        var receipt = self
        receipt.directoryNumber = try Self.number(directory)
        let file = Self.location(id, paths: paths)
        try WorkshopDownload.prepareDirectory(file.deletingLastPathComponent())
        try JSONEncoder().encode(receipt).write(to: file, options: .atomic)
    }

    static func read(_ project: WallpaperProject, paths: KeiraFileSystemPaths) -> WorkshopReceipt? {
        guard let id = project.workshopID, WorkshopLinks(id) != nil,
              project.directoryURL.standardizedFileURL.path == paths.importedWallpapersRoot.appendingPathComponent(id).path
        else { return nil }
        let file = location(id, paths: paths)
        guard file.standardizedFileURL.path == file.resolvingSymlinksInPath().path,
              let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              attrs.isRegularFile == true, let size = attrs.fileSize, size > 0, size <= 1024,
              let data = try? Data(contentsOf: file), let receipt = try? JSONDecoder().decode(Self.self, from: data),
              receipt.id == id, (1...2).contains(receipt.versions.count),
              receipt.versions.keys.allSatisfy({ WorkshopLinks($0) != nil }),
              let current = try? number(project.directoryURL), receipt.directoryNumber == current
        else { return nil }
        return receipt
    }

    static func updates(for projects: [WallpaperProject], paths: KeiraFileSystemPaths,
                        showsMatureContent: Bool,
                        lookup: @Sendable ([String]) async throws -> [SteamWorkshopItem]) async throws -> Set<String> {
        var receipts = [WorkshopReceipt]()
        for project in projects where showsMatureContent || project.contentRating == .everyone {
            try Task.checkCancellation()
            if let receipt = read(project, paths: paths) { receipts.append(receipt) }
        }
        let ids = Set(receipts.flatMap { $0.versions.keys }).sorted()
        var dates = [String: Date]()
        for offset in stride(from: 0, to: ids.count, by: 100) {
            try Task.checkCancellation()
            let batch = Array(ids[offset...].prefix(100))
            for item in try await lookup(batch) where batch.contains(item.id) && WorkshopDownload.supports(item)
                && item.isVisible(showsMatureContent: showsMatureContent) {
                dates[item.id] = item.updatedAt
            }
        }
        return Set(receipts.compactMap { receipt in
            receipt.versions.contains { key, oldDate in (dates[key] ?? oldDate) > oldDate } ? receipt.id : nil
        })
    }
}

@MainActor @Observable
final class WorkshopUpdateMonitor {
    static let shared = WorkshopUpdateMonitor()
    static let preference = "workshop.checkLocalUpdates"
    private(set) var checking = false
    private(set) var lastCheck: Date?
    private(set) var failed = false
    private(set) var pending = Set<String>()

    func check(library: WallpaperStore, automatic: Bool) async {
        let credentials = SteamWorkshopCredentials.shared
        guard let session = credentials.activeSteamSession, !checking else { return }
        if automatic, let lastCheck, Date().timeIntervalSince(lastCheck) < 86_400 { return }
        checking = true
        defer { checking = false }
        let projects = library.projects.filter { !library.isHidden($0) }
        let mature = library.settings.showsMatureContent
        do {
            let results = try await WorkshopReceipt.updates(for: projects, paths: .current, showsMatureContent: mature) { ids in
                guard await MainActor.run(body: { credentials.activeSteamSession == session }) else { throw CancellationError() }
                return try await SteamWorkshopAPIClient().publicDetails(ids)
            }
            guard !Task.isCancelled, credentials.activeSteamSession == session else { return }
            pending = results
            failed = false
            lastCheck = .now
        } catch {
            if !Task.isCancelled, credentials.activeSteamSession == session { failed = true }
        }
    }
}
