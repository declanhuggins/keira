/// Stages every renderer required by a desktop configuration before exposing
/// any of them to the live window set. The commit closure is deliberately
/// nonthrowing: once it runs, construction has succeeded for every target and
/// ownership of all prepared candidates transfers to the caller.
enum DesktopRendererApplyTransaction {
    struct PreparedCandidate<Target, Candidate> {
        let target: Target
        let candidate: Candidate
    }

    static func perform<State, Target, Candidate>(
        proposedState: State,
        targets: [Target],
        buildCandidate: (Target) throws -> Candidate,
        discardCandidate: (Candidate) -> Void,
        commit: (State, [PreparedCandidate<Target, Candidate>]) -> Void
    ) throws {
        var prepared: [PreparedCandidate<Target, Candidate>] = []
        prepared.reserveCapacity(targets.count)

        do {
            for target in targets {
                prepared.append(
                    PreparedCandidate(
                        target: target,
                        candidate: try buildCandidate(target)
                    )
                )
            }
        } catch {
            // Tear down in the opposite order from construction. Renderer
            // implementations can own process, WebKit, and AVFoundation state;
            // none of those unused candidates may survive a failed apply.
            for item in prepared.reversed() {
                discardCandidate(item.candidate)
            }
            throw error
        }

        commit(proposedState, prepared)
    }
}
