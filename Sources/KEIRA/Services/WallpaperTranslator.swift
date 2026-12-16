import Foundation
import Translation

extension WallpaperTranslationRequest {
    static func results(for requests: [Self], translate: @escaping WallpaperTitleIndex.Translate) async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { group in
            for request in requests {
                _ = group.addTaskUnlessCancelled { (request.text, await translate(request)) }
            }
            var result: [String: String] = [:]
            for await (original, text) in group {
                if let text, !text.isEmpty, text != original { result[original] = text }
            }
            return result
        }
    }
}

/// One worker owns the non-Sendable system sessions. Visible text can jump
/// ahead of queued index work, including when both ask for the same title.
@available(macOS 26, *)
actor WallpaperTranslator {
    typealias Request = WallpaperTranslationRequest
    static let shared = WallpaperTranslator()
    typealias BatchProvider = @Sendable ([Request]) async -> [Int: String]
    private let provider: BatchProvider?

    init(provider: BatchProvider? = nil) {
        self.provider = provider
    }

    private struct Pair: Hashable, Sendable {
        let source: String
        let target: String
        let revision: Int
    }
    private struct Pending {
        let pair: Pair
        var visible: Bool
        var waiters: [UUID: CheckedContinuation<String?, Never>] = [:]
    }
    private enum Cached { case original, translated(String) }
    private var cache: [Request: Cached] = [:]
    private var pending: [Request: Pending] = [:]
    private var queue: [Request] = []
    private var wake: AsyncStream<Void>.Continuation?
    private var idleTask: Task<Void, Never>?
    private var idleGeneration = 0

    func translate(_ request: Request, visible: Bool = true) async -> String? {
        guard !Task.isCancelled, !request.text.isEmpty, request.text.utf8.count <= 8192 else { return nil }
        if let cached = cache[request] {
            if case let .translated(value) = cached { return value }
            return nil
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if pending[request] == nil {
                    guard let source = Request.source(for: request.text, target: request.target) else {
                        remember(.original, for: request)
                        continuation.resume(returning: nil)
                        return
                    }
                    let pair = Pair(source: source, target: request.target, revision: request.revision)
                    pending[request] = Pending(pair: pair, visible: visible)
                    queue.append(request)
                }
                if visible { pending[request]?.visible = true }
                pending[request]?.waiters[id] = continuation
                idleGeneration &+= 1
                idleTask?.cancel()
                idleTask = nil
                if wake == nil {
                    let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                    wake = signal
                    Task.detached(priority: .userInitiated) { await self.drain(events) }
                }
                wake?.yield(())
            }
        } onCancel: {
            Task { await self.cancel(request, id: id) }
        }
    }

    private func cancel(_ request: Request, id: UUID) {
        pending[request]?.waiters.removeValue(forKey: id)?.resume(returning: nil)
        if pending[request]?.waiters.isEmpty == true, let index = queue.firstIndex(of: request) {
            queue.remove(at: index)
            pending[request] = nil
        }
    }

    private func nextBatch() -> (Pair, [Request])? {
        guard let first = queue.first(where: { pending[$0]?.visible == true }) ?? queue.first,
              let next = pending[first] else {
            // Keep sessions warm between index chunks and nearby selections,
            // then release them once interaction has stopped.
            if idleTask == nil {
                let generation = idleGeneration
                idleTask = Task {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    guard generation == idleGeneration else { return }
                    wake?.finish()
                    wake = nil
                    idleTask = nil
                }
            }
            return nil
        }
        // A running batch cannot yield to a new selection. Keep indexing slices short.
        let batchLimit = next.visible ? 16 : 4
        var batch: [Request] = []
        var bytes = 0
        queue.removeAll { request in
            guard let entry = pending[request], entry.pair == next.pair, entry.visible == next.visible,
                  batch.count < batchLimit, bytes + request.text.utf8.count <= 16384 else { return false }
            batch.append(request)
            bytes += request.text.utf8.count
            return true
        }
        return (next.pair, batch)
    }

    private nonisolated func drain(_ events: AsyncStream<Void>) async {
        var sessions: [Pair: TranslationSession] = [:]
        var missing = Set<Pair>()
        let availability = LanguageAvailability()
        for await _ in events {
            while let (pair, batch) = await nextBatch() {
                if let provider {
                    await finish(batch, results: provider(batch))
                    continue
                }
                if sessions[pair] == nil, !missing.contains(pair) {
                    let source = Locale.Language(identifier: pair.source)
                    let target = Locale.Language(identifier: pair.target)
                    if await availability.status(from: source, to: target) == .installed {
                        if sessions.count >= 3, let old = sessions.keys.first { sessions[old] = nil }
                        sessions[pair] = TranslationSession(installedSource: source, target: target)
                    } else {
                        missing.insert(pair)
                    }
                }
                guard let session = sessions[pair] else {
                    await finish(batch, results: [:], unavailable: true)
                    continue
                }
                let inputs = batch.enumerated().map {
                    TranslationSession.Request(sourceText: $0.element.text, clientIdentifier: String($0.offset))
                }
                var results: [Int: String] = [:]
                do {
                    for response in try await session.translations(from: inputs) {
                        guard let id = response.clientIdentifier.flatMap(Int.init),
                              batch.indices.contains(id), !response.targetText.isEmpty,
                              response.targetText.utf8.count <= 16384 else { continue }
                        results[id] = response.targetText
                    }
                } catch {
                    // Do not memoize temporary failures.
                    sessions[pair] = nil
                }
                await finish(batch, results: results)
            }
        }
    }

    private func finish(_ batch: [Request], results: [Int: String], unavailable: Bool = false) {
        for (index, request) in batch.enumerated() {
            let value = results[index]
            if let value { remember(.translated(value), for: request) }
            else if unavailable { remember(.original, for: request) }
            guard let entry = pending.removeValue(forKey: request) else { continue }
            for waiter in entry.waiters.values { waiter.resume(returning: value) }
        }
    }

    private func remember(_ result: Cached, for request: Request) {
        if cache.count >= 2048, let key = cache.keys.first { cache[key] = nil }
        cache[request] = result
    }
}
