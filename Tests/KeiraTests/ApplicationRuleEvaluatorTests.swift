import Foundation
import XCTest
@testable import Keira

final class ApplicationRuleEvaluatorTests: XCTestCase {
    func testWinningRuleCarriesContentActionWithoutChangingPlaybackRanking() throws {
        let playlistID = UUID()
        let rule = ApplicationRule(
            id: UUID(),
            bundleIdentifier: "com.example.Editor",
            condition: .isFocused,
            action: .mute,
            contentAction: .playlist(playlistID: playlistID),
            priority: 42
        )

        let decision = try XCTUnwrap(ApplicationRuleEvaluator.evaluate(
            rules: ApplicationRuleSet(rules: [rule]),
            state: ApplicationRuleState(applications: [
                ApplicationActivity(bundleIdentifier: "com.example.Editor", isRunning: true, isFocused: true)
            ])
        ))

        XCTAssertEqual(decision.action, .mute)
        XCTAssertEqual(decision.contentAction, .playlist(playlistID: playlistID))
        XCTAssertEqual(decision.matchedRuleID, rule.id)
    }

    func testNoMatchingRuleReturnsNoOverride() {
        let rules = ApplicationRuleSet(rules: [
            makeRule(
                bundleIdentifier: "com.example.Editor",
                condition: .isRunning,
                action: .pause
            ),
        ])

        XCTAssertNil(
            ApplicationRuleEvaluator.evaluate(
                rules: rules,
                state: ApplicationRuleState(applications: [
                    ApplicationActivity(
                        bundleIdentifier: "com.example.Browser",
                        isRunning: true
                    ),
                ])
            )
        )
    }

    func testRunningFocusedAndFullscreenConditionsMatchOnlyTheirObservedState() {
        let running = makeRule(condition: .isRunning, action: .keepRunning)
        let focused = makeRule(condition: .isFocused, action: .pause)
        let fullscreen = makeRule(condition: .isFullscreen, action: .stopAndRelease)
        let rules = ApplicationRuleSet(rules: [running, focused, fullscreen])

        let runningDecision = evaluate(
            rules,
            activity: ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true
            )
        )
        XCTAssertEqual(runningDecision?.matchedRuleID, running.id)

        let focusedDecision = evaluate(
            rules,
            activity: ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true,
                isFocused: true
            )
        )
        XCTAssertEqual(focusedDecision?.matchedRuleID, focused.id)

        let fullscreenDecision = evaluate(
            rules,
            activity: ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true,
                isFocused: true,
                isFullscreen: true
            )
        )
        XCTAssertEqual(fullscreenDecision?.matchedRuleID, fullscreen.id)
    }

    func testExplicitPriorityWinsBeforeConditionSpecificity() {
        let highPriorityRunning = makeRule(
            id: uuid(1),
            condition: .isRunning,
            action: .pause,
            priority: 20
        )
        let lowerPriorityFullscreen = makeRule(
            id: uuid(2),
            condition: .isFullscreen,
            action: .stopAndRelease,
            priority: 19
        )

        let decision = evaluate(
            ApplicationRuleSet(rules: [lowerPriorityFullscreen, highPriorityRunning]),
            activity: ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true,
                isFocused: true,
                isFullscreen: true
            )
        )

        XCTAssertEqual(decision?.matchedRuleID, highPriorityRunning.id)
        XCTAssertEqual(decision?.action, .pause)
    }

    func testSpecificityWinsBeforeActionSafetyAtEqualPriority() {
        let broadStop = makeRule(
            id: uuid(1),
            condition: .isRunning,
            action: .stopAndRelease
        )
        let specificKeepRunning = makeRule(
            id: uuid(2),
            condition: .isFullscreen,
            action: .keepRunning
        )

        let decision = evaluate(
            ApplicationRuleSet(rules: [broadStop, specificKeepRunning]),
            activity: ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true,
                isFullscreen: true
            )
        )

        XCTAssertEqual(decision?.matchedRuleID, specificKeepRunning.id)
        XCTAssertEqual(decision?.action, .keepRunning)
    }

    func testSaferActionBreaksAnEqualPriorityAndSpecificityTie() {
        let keepRunning = makeRule(
            id: uuid(1),
            condition: .isFocused,
            action: .keepRunning
        )
        let pause = makeRule(
            id: uuid(2),
            condition: .isFocused,
            action: .pause
        )
        let stop = makeRule(
            id: uuid(3),
            condition: .isFocused,
            action: .stopAndRelease
        )

        let decision = evaluate(
            ApplicationRuleSet(rules: [keepRunning, pause, stop]),
            activity: ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true,
                isFocused: true
            )
        )

        XCTAssertEqual(decision?.matchedRuleID, stop.id)
        XCTAssertEqual(decision?.action, .stopAndRelease)
    }

    func testTiesAreStableAcrossRuleOrder() {
        let zeta = makeRule(
            id: uuid(9),
            bundleIdentifier: "com.example.Zeta",
            condition: .isRunning,
            action: .pause
        )
        let alpha = makeRule(
            id: uuid(8),
            bundleIdentifier: "com.example.Alpha",
            condition: .isRunning,
            action: .pause
        )
        let state = ApplicationRuleState(applications: [
            ApplicationActivity(bundleIdentifier: "com.example.Zeta", isRunning: true),
            ApplicationActivity(bundleIdentifier: "com.example.Alpha", isRunning: true),
        ])

        let forward = ApplicationRuleEvaluator.evaluate(
            rules: ApplicationRuleSet(rules: [zeta, alpha]),
            state: state
        )
        let reversed = ApplicationRuleEvaluator.evaluate(
            rules: ApplicationRuleSet(rules: [alpha, zeta]),
            state: state
        )

        XCTAssertEqual(forward, reversed)
        XCTAssertEqual(forward?.matchedRuleID, alpha.id)
        XCTAssertEqual(forward?.bundleIdentifier, "com.example.alpha")
    }

    func testStableRuleIDBreaksAnOtherwiseExactTie() {
        let laterID = makeRule(id: uuid(20), action: .pause)
        let earlierID = makeRule(id: uuid(10), action: .pause)

        let decision = evaluate(
            ApplicationRuleSet(rules: [laterID, earlierID]),
            activity: ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true
            )
        )

        XCTAssertEqual(decision?.matchedRuleID, earlierID.id)
    }

    func testBundleIdentifierMatchingIsCanonicalAndCaseInsensitive() {
        let rule = makeRule(
            bundleIdentifier: "COM.Example.Renderer",
            action: .pause
        )
        let state = ApplicationRuleState(applications: [
            ApplicationActivity(
                bundleIdentifier: "com.example.renderer",
                isRunning: true
            ),
        ])

        let decision = ApplicationRuleEvaluator.evaluate(
            rules: ApplicationRuleSet(rules: [rule]),
            state: state
        )

        XCTAssertEqual(decision?.matchedRuleID, rule.id)
        XCTAssertEqual(decision?.bundleIdentifier, "com.example.renderer")
    }

    func testDuplicateProcessObservationsAreMergedByBundleIdentifier() {
        let rule = makeRule(condition: .isFullscreen, action: .pause)
        let state = ApplicationRuleState(applications: [
            ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier.uppercased(),
                isRunning: true
            ),
            ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true,
                isFullscreen: true
            ),
        ])

        XCTAssertEqual(state.applications.count, 1)
        XCTAssertTrue(state.applications[0].isFullscreen)
        XCTAssertEqual(
            ApplicationRuleEvaluator.evaluate(
                rules: ApplicationRuleSet(rules: [rule]),
                state: state
            )?.matchedRuleID,
            rule.id
        )
    }

    func testFocusedOrFullscreenObservationImpliesRunning() {
        let focused = ApplicationActivity(
            bundleIdentifier: defaultBundleIdentifier,
            isRunning: false,
            isFocused: true
        )
        let fullscreen = ApplicationActivity(
            bundleIdentifier: defaultBundleIdentifier,
            isRunning: false,
            isFullscreen: true
        )

        XCTAssertTrue(focused.isRunning)
        XCTAssertTrue(fullscreen.isRunning)
    }

    func testDisabledRuleIsIgnoredEvenAtHigherPriority() {
        let disabled = makeRule(
            id: uuid(1),
            action: .stopAndRelease,
            priority: 100,
            isEnabled: false
        )
        let enabled = makeRule(id: uuid(2), action: .keepRunning)

        let decision = evaluate(
            ApplicationRuleSet(rules: [disabled, enabled]),
            activity: ApplicationActivity(
                bundleIdentifier: defaultBundleIdentifier,
                isRunning: true
            )
        )

        XCTAssertEqual(decision?.matchedRuleID, enabled.id)
        XCTAssertEqual(decision?.action, .keepRunning)
    }

    private let defaultBundleIdentifier = "com.example.Renderer"

    private func evaluate(
        _ rules: ApplicationRuleSet,
        activity: ApplicationActivity
    ) -> ApplicationRuleDecision? {
        ApplicationRuleEvaluator.evaluate(
            rules: rules,
            state: ApplicationRuleState(applications: [activity])
        )
    }

    private func makeRule(
        id: UUID = UUID(),
        bundleIdentifier: String = "com.example.Renderer",
        condition: ApplicationRuleCondition = .isRunning,
        action: ApplicationRuleAction,
        priority: Int = 0,
        isEnabled: Bool = true
    ) -> ApplicationRule {
        ApplicationRule(
            id: id,
            bundleIdentifier: bundleIdentifier,
            condition: condition,
            action: action,
            priority: priority,
            isEnabled: isEnabled
        )
    }

    private func uuid(_ suffix: Int) -> UUID {
        UUID(
            uuidString: String(
                format: "10000000-0000-0000-0000-%012d",
                suffix
            )
        )!
    }
}
