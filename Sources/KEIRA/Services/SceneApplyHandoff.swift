import Foundation

/// Cancelling a provider command mid-switch tears down its process. Give an
/// already-issued command a bounded chance to finish, keeping just the newest
/// waiting selection. Preflight and post-apply work remain cancellable.
@MainActor
final class SceneApplyHandoff {
    private var latest: Task<Void, Never>?
    private var rendering: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    func submit(_ operation: @escaping @MainActor () async -> Void) {
        if latest != rendering { latest?.cancel() }
        let previous = rendering
        if let previous, deadline == nil {
            deadline = Task {
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                previous.cancel()
            }
        }
        latest = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    func withProvider(_ apply: @MainActor () async throws -> Void) async throws {
        try Task.checkCancellation()
        rendering = latest
        defer {
            deadline?.cancel()
            deadline = nil
            rendering = nil
        }
        try await apply()
    }

    func cancel() {
        latest?.cancel()
        rendering?.cancel()
        deadline?.cancel()
        deadline = nil
    }
}
