import Foundation

/// Cancelling a provider command mid-switch tears down its process. Give an
/// already-issued command a bounded chance to finish, keeping just the newest
/// waiting selection. Preflight and post-apply work remain cancellable.
@MainActor
final class SceneApplyHandoff {
    struct Request {
        let project: WallpaperProject
        let remember: Bool
        let generation = UUID()
    }

    private var latest: Task<Void, Never>?
    private var rendering: Task<Void, Never>?
    private var issued: Request?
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

    /// B is already rendering, C is queued, and the user returns to B.
    /// Restore B's ownership of the eventual result and withdraw C's timeout.
    func reselectIssued(_ project: WallpaperProject, remember: Bool) -> Request? {
        guard let issued, issued.project == project, issued.remember == remember,
              let rendering, !rendering.isCancelled else { return nil }
        if latest != rendering { latest?.cancel() }
        latest = rendering
        deadline?.cancel()
        deadline = nil
        return issued
    }

    func withProvider(_ request: Request, _ apply: @MainActor () async throws -> Void) async throws {
        try Task.checkCancellation()
        rendering = latest
        issued = request
        defer {
            issued = nil
            deadline?.cancel()
            deadline = nil
            rendering = nil
        }
        try await apply()
    }

    func invalidateIssuedRequest() {
        issued = nil
    }

    func cancel() {
        latest?.cancel()
        rendering?.cancel()
        deadline?.cancel()
        deadline = nil
    }
}
