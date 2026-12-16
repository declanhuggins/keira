import Foundation
import Observation

/// Alternate names belong to a language and the exact source text, never to
/// a mutable project ID. Duplicate titles share one translation.
@MainActor @Observable
final class WallpaperTitleIndex {
    struct Configuration: Codable, Equatable, Sendable {
        let target: String
        let revision: Int
    }

    typealias Translate = @Sendable (WallpaperTranslationRequest) async -> String?

    private(set) var translations: [String: String] = [:]
    private(set) var total = 0
    private(set) var checked = 0
    private(set) var restoring = false
    var isIndexing: Bool { checked < total }

    private(set) var configuration: Configuration?
    @ObservationIgnored private var sources: Set<String> = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var changed: (@MainActor () -> Void)?

    func matches(_ project: WallpaperProject, query: String) -> Bool {
        project.translatesTitle ? matches(project.title, query: query)
            : query.isEmpty || project.title.localizedStandardContains(query)
    }

    func matches(_ original: String, query: String) -> Bool {
        query.isEmpty || original.localizedStandardContains(query)
            || translations[original]?.localizedStandardContains(query) == true
    }

    func cached(_ request: WallpaperTranslationRequest) -> String? {
        guard configuration?.target == request.target, configuration?.revision == request.revision else { return nil }
        return translations[request.text]
    }

    // A visible card may finish ahead of the background pass. Its displayed
    // name should be searchable immediately, even while the user is typing.
    func record(_ text: String, for request: WallpaperTranslationRequest) {
        guard configuration?.target == request.target, configuration?.revision == request.revision,
              sources.contains(request.text), translations[request.text] == nil, text != request.text else { return }
        translations[request.text] = text
        changed?()
    }

    @discardableResult
    func update(titles: [String], configuration next: Configuration?,
                cache: WallpaperTitleCache? = nil,
                translate: @escaping Translate, onChange: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        var unique: Set<String> = []
        let originals = next == nil ? [] : titles.filter {
            !$0.isEmpty && $0.utf8.count <= 8192 && unique.insert($0).inserted
        }
        guard next != configuration || unique != sources else { return task }
        // Only the most recent catalog and language may publish results.
        task?.cancel()
        task = nil
        translations = next == configuration ? translations.filter { unique.contains($0.key) } : [:]
        configuration = next
        sources = unique
        changed = onChange
        let pending = originals.filter { translations[$0] == nil }
        restoring = cache != nil && !pending.isEmpty
        total = originals.count
        checked = total - pending.count
        onChange()
        guard let next else {
            guard let cache else { return nil }
            return Task { await cache.clear() }
        }
        guard !pending.isEmpty else { return nil }

        let job = Task(priority: .utility) { [weak self] in
            var remaining = pending
            if let cache {
                let restored = await cache.restore(pending, configuration: next)
                guard !Task.isCancelled, let self else { return }
                self.restoring = false
                if !restored.isEmpty {
                    self.translations.merge(restored) { current, _ in current }
                    remaining.removeAll { self.translations[$0] != nil }
                    self.checked = self.total - remaining.count
                    onChange()
                }
            }
            // Keep the admission window small so newly visible text can
            // preempt the next batch without queuing the entire library.
            for start in stride(from: 0, to: remaining.count, by: 24) {
                guard !Task.isCancelled else { return }
                let end = min(start + 24, remaining.count)
                let requests = remaining[start..<end].compactMap { title -> WallpaperTranslationRequest? in
                    let request = WallpaperTranslationRequest(text: title, target: next.target, revision: next.revision)
                    return self?.cached(request) == nil ? request : nil
                }
                let batch = await WallpaperTranslationRequest.results(for: requests, translate: translate)
                guard !Task.isCancelled, let self else { return }
                if !batch.isEmpty { self.translations.merge(batch) { current, _ in current } }
                self.checked = self.total - remaining.count + end
                if !batch.isEmpty || end == remaining.count { onChange() }
                // Checkpoint large libraries so an early quit preserves progress.
                if let cache, end == remaining.count || end.isMultiple(of: 96) {
                    await cache.save(self.translations, configuration: next)
                }
            }
        }
        task = job
        return job
    }
}
