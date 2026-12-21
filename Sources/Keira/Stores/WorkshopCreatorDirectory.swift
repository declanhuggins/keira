import Foundation
import Observation

/// Shared by both inspectors and the Discover grid for one credential session.
@MainActor
final class WorkshopCreatorDirectory {
    struct Creator: Equatable {
        let id: String
        let name: String
    }

    private struct File: Sendable {
        let creatorID: String
        let resolution: String?
    }

    private let client: SteamWorkshopAPIClient
    private let files = Batch<File>()
    private let names = Batch<String>()
    private var visibleIDs = Set<String>()
    private var scheduled: Task<Void, Never>?
    private var revision = 0

    init(client: SteamWorkshopAPIClient) {
        self.client = client
    }

    func creator(for fileID: String, creatorID: String?) -> Creator? {
        guard let id = creatorID ?? files[fileID]?.creatorID, let name = names[id] else { return nil }
        return Creator(id: id, name: name)
    }

    func resolution(for fileID: String) -> String? { files[fileID]?.resolution }

    // Lazy grids and shelves mount several tiles together. Collect their IDs
    // for one GetPlayerSummaries request without holding up the grid.
    func enqueue(_ id: String, apiKey: String) {
        guard visibleIDs.count < 100, !names.contains(id), WorkshopLinks(id) != nil else { return }
        visibleIDs.insert(id)
        guard scheduled == nil else { return }
        scheduled = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                guard let self else { return }
                let ids = Array(self.visibleIDs)
                self.visibleIDs.removeAll(keepingCapacity: true)
                await self.loadNames(ids, apiKey: apiKey)
                guard !Task.isCancelled else { return }
                if self.visibleIDs.isEmpty {
                    self.scheduled = nil
                    return
                }
            }
        }
    }

    func rememberFeatured(_ featured: [String: String]) {
        names.remember(featured, requested: Set(featured.keys))
    }

    func loadNames(_ ids: [String], apiKey: String) async {
        await names.load(ids) { [client] missing in
            try await client.creatorNames(for: missing, apiKey: apiKey)
        }
    }

    // Library projects lack Steam author IDs. Resolve a small window in display
    // order, retaining only author IDs and the resolution by file.
    func resolveLibraryFile(_ id: String, neighbors: [String], apiKey: String) async {
        guard WorkshopLinks(id) != nil else { return }
        let session = revision
        let ids = [id] + neighbors.prefix(8)
        let missing = ids.filter { !files.contains($0) && WorkshopLinks($0) != nil }
        // If the previous selection already requested this file, use that
        // batch immediately, even when the window has shifted by one item.
        if let pending = files.pending(id) {
            await pending.value
        } else if missing.contains(id) || missing.count >= 3 {
            await files.load(missing) { [client] missing in
                let items = try await client.publicDetails(missing)
                var result = [String: File]()
                for item in items where !item.isCollection {
                    result[item.id] = File(creatorID: item.creatorID, resolution: item.displayResolution)
                }
                return result
            }
        }
        guard !Task.isCancelled, revision == session else { return }
        await loadNames(ids.compactMap { files[$0]?.creatorID }, apiKey: apiKey)
    }

    func clear() {
        revision &+= 1
        scheduled?.cancel()
        scheduled = nil
        visibleIDs.removeAll()
        files.clear()
        names.clear()
    }

    /// A selection can join a batch started by another inspector or tile.
    /// Keep one transfer per endpoint so rapid navigation cannot build a queue
    /// of requests for items that have already gone off screen.
    @MainActor @Observable
    fileprivate final class Batch<Value: Sendable> {
        private struct Entry {
            let value: Value?
            let expires: ContinuousClock.Instant
        }

        private var entries: [String: Entry] = [:]
        @ObservationIgnored private var active: (ids: Set<String>, task: Task<Void, Never>)?
        @ObservationIgnored private var retryAfter: ContinuousClock.Instant?

        func contains(_ id: String) -> Bool {
            guard let entry = entries[id] else { return false }
            return entry.expires > .now
        }

        subscript(_ id: String) -> Value? {
            contains(id) ? entries[id]?.value : nil
        }

        func pending(_ id: String) -> Task<Void, Never>? {
            guard let active, active.ids.contains(id) else { return nil }
            return active.task
        }

        func load(_ ids: [String], fetch: @escaping @Sendable ([String]) async throws -> [String: Value]) async {
            var missing = Set(ids.filter { !contains($0) && WorkshopLinks($0) != nil })
            while let active, !missing.isEmpty {
                missing.subtract(active.ids)
                await active.task.value
                guard !Task.isCancelled, !active.task.isCancelled else { return }
            }
            guard !missing.isEmpty, !Task.isCancelled, retryAfter.map({ $0 <= .now }) != false else { return }
            let requested = missing
            let task = Task {
                do {
                    let result = try await fetch(Array(requested))
                    guard !Task.isCancelled else { return }
                    remember(result, requested: requested)
                } catch {
                    guard !Task.isCancelled else { return }
                    retryAfter = .now.advanced(by: error as? SteamWorkshopAPIError == .rateLimited ? .seconds(60) : .seconds(5))
                }
                active = nil
            }
            active = (requested, task)
            await task.value
        }

        func remember(_ result: [String: Value], requested: Set<String>) {
            // Steam accepts at most 100 IDs per request. Evict older entries
            // incrementally instead of flushing every warm inspector at once.
            if entries.count + requested.count > 512 {
                for entry in entries.sorted(by: { $0.value.expires < $1.value.expires }).prefix(128) {
                    entries[entry.key] = nil
                }
            }
            for id in requested {
                let value = result[id]
                let lifetime: Duration = value == nil ? .seconds(60) : .seconds(600)
                entries[id] = Entry(value: value, expires: .now.advanced(by: lifetime))
            }
        }

        func clear() {
            active?.task.cancel()
            active = nil
            retryAfter = nil
            entries.removeAll()
        }
    }
}
