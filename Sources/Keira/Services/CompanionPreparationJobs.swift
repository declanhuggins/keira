import Foundation

/// Owns explicitly requested work independently of the HTTP connection.
/// Duplicate taps and reconnects attach to the same job.
actor CompanionPreparationJobs {
    enum Phase: String, Sendable {
        case queued, rendering, waitingForSteam, available, failed
    }
    struct Status: Sendable {
        var phase: Phase
        var message: String?
    }
    private var statuses: [String: Status] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var stopped = false

    func status(_ id: String) -> Status? { statuses[id] }

    func submit(
        _ id: String,
        operation: @escaping @Sendable () async throws -> Bool,
        waiting: @escaping @Sendable () async -> Void,
        failed: @escaping @Sendable (String) async -> Void
    ) -> Status {
        if let status = statuses[id], tasks[id] != nil { return status }
        // Bound retained job history; active tasks are never evicted.
        if statuses.count >= 1_024 {
            statuses = statuses.filter { tasks[$0.key] != nil }
        }
        guard !stopped, tasks.count < 16 else {
            return Status(phase: .failed, message: "The desktop is busy. Try again shortly.")
        }
        statuses[id] = Status(phase: .queued)
        tasks[id] = Task {
            do {
                for attempt in 0..<720 {
                    try Task.checkCancellation()
                    if try await operation() {
                        self.finish(id, status: Status(phase: .available))
                        return
                    }
                    self.setPhase(id, .waitingForSteam)
                    if attempt == 0 { await waiting() }
                    try await Task.sleep(for: .seconds(5))
                }
                throw NativeCompanionCatalogError.unsafeItem("Steam has not finished downloading this wallpaper. Try again when it is available.")
            } catch is CancellationError {
                self.finish(id, status: Status(phase: .failed, message: "Desktop preparation stopped."))
            } catch {
                let message = String(error.localizedDescription.prefix(512))
                self.finish(id, status: Status(phase: .failed, message: message))
                await failed(message)
            }
        }
        return Status(phase: .queued)
    }

    func setPhase(_ id: String, _ phase: Phase) {
        guard tasks[id] != nil else { return }
        statuses[id] = Status(phase: phase)
    }

    func stop() {
        stopped = true
        for task in tasks.values { task.cancel() }
    }

    private func finish(_ id: String, status: Status) {
        statuses[id] = status
        tasks[id] = nil
    }
}
