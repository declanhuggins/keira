import XCTest
@testable import KEIRA

final class DesktopRendererApplyTransactionTests: XCTestCase {
    private enum ConstructionError: Error, Equatable {
        case rejectedTarget(Int)
    }

    func testConstructionFailureLeavesLiveStateUntouchedAndDiscardsCandidates() {
        var activeState = "last-known-good"
        var liveRenderers = [1: "old-primary", 2: "old-secondary"]
        var discarded: [String] = []
        var didCommit = false

        XCTAssertThrowsError(
            try DesktopRendererApplyTransaction.perform(
                proposedState: "replacement",
                targets: [1, 2, 3],
                buildCandidate: { target in
                    if target == 3 {
                        throw ConstructionError.rejectedTarget(target)
                    }
                    return "candidate-\(target)"
                },
                discardCandidate: { discarded.append($0) },
                commit: { state, candidates in
                    didCommit = true
                    activeState = state
                    liveRenderers = Dictionary(
                        uniqueKeysWithValues: candidates.map {
                            ($0.target, $0.candidate)
                        }
                    )
                }
            )
        ) { error in
            XCTAssertEqual(error as? ConstructionError, .rejectedTarget(3))
        }

        XCTAssertFalse(didCommit)
        XCTAssertEqual(activeState, "last-known-good")
        XCTAssertEqual(liveRenderers, [1: "old-primary", 2: "old-secondary"])
        XCTAssertEqual(discarded, ["candidate-2", "candidate-1"])
    }

    func testCommitRunsOnlyAfterEveryCandidateHasBeenConstructed() throws {
        var events: [String] = []
        var activeState = "old"
        var liveRenderers: [Int: String] = [:]

        try DesktopRendererApplyTransaction.perform(
            proposedState: "new",
            targets: [10, 20],
            buildCandidate: { target in
                events.append("build-\(target)")
                return "renderer-\(target)"
            },
            discardCandidate: { candidate in
                XCTFail("Committed candidate was unexpectedly discarded: \(candidate)")
            },
            commit: { state, candidates in
                events.append("commit")
                activeState = state
                liveRenderers = Dictionary(
                    uniqueKeysWithValues: candidates.map {
                        ($0.target, $0.candidate)
                    }
                )
            }
        )

        XCTAssertEqual(events, ["build-10", "build-20", "commit"])
        XCTAssertEqual(activeState, "new")
        XCTAssertEqual(liveRenderers, [10: "renderer-10", 20: "renderer-20"])
    }
}
