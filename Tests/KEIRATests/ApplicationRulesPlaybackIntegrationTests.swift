import Foundation
import XCTest
@testable import KEIRA

final class ApplicationRulesPlaybackIntegrationTests: XCTestCase {
    func testMatchingApplicationRuleMapsIntoPlaybackDecisionWithEvidence() {
        let rule = makeRule(condition: .isFocused, action: .stopAndRelease)
        let decision = evaluate(
            state: stateForMatchingApplication(isFocused: true),
            rules: ApplicationRuleSet(rules: [rule])
        )

        XCTAssertEqual(decision.action, .stopAndRelease)
        XCTAssertEqual(decision.reason, .applicationRule)
        XCTAssertEqual(decision.applicationRuleDecision?.matchedRuleID, rule.id)
        XCTAssertEqual(decision.applicationRuleDecision?.bundleIdentifier, bundleIdentifier)
    }

    func testMuteApplicationRuleMapsToRendererMuteAction() {
        let rule = makeRule(condition: .isFocused, action: .mute)
        let decision = evaluate(
            state: stateForMatchingApplication(isFocused: true),
            rules: ApplicationRuleSet(rules: [rule])
        )

        XCTAssertEqual(decision.action, .mute)
        XCTAssertEqual(decision.reason, .applicationRule)
    }

    func testKeepRunningRuleOverridesGenericFullscreenBehavior() {
        let rule = makeRule(condition: .isFullscreen, action: .keepRunning)
        let state = stateForMatchingApplication(
            isFullscreen: true,
            isAnotherApplicationFullscreen: true
        )

        let decision = evaluate(
            state: state,
            rules: ApplicationRuleSet(rules: [rule]),
            fullscreenBehavior: .stopAndRelease
        )

        XCTAssertEqual(decision.action, .play)
        XCTAssertEqual(decision.reason, .applicationRule)
    }

    func testManualPauseAndSleepRemainAboveApplicationRules() {
        let rule = makeRule(condition: .isRunning, action: .keepRunning)
        let rules = ApplicationRuleSet(rules: [rule])

        var state = stateForMatchingApplication()
        state.isManuallyPaused = true
        XCTAssertEqual(evaluate(state: state, rules: rules).reason, .manualPause)

        state.isSystemSleeping = true
        let sleeping = evaluate(state: state, rules: rules)
        XCTAssertEqual(sleeping.action, .stopAndRelease)
        XCTAssertEqual(sleeping.reason, .systemSleep)
    }

    func testBatteryAndLowPowerSafeguardsRemainAboveMatchingRule() {
        let rule = makeRule(condition: .isRunning, action: .keepRunning)
        let rules = ApplicationRuleSet(rules: [rule])

        var state = stateForMatchingApplication()
        state.isOnBatteryPower = true
        let battery = evaluate(state: state, rules: rules, pauseOnBattery: true)
        XCTAssertEqual(battery.action, .pause)
        XCTAssertEqual(battery.reason, .batteryPower)
        XCTAssertNil(battery.applicationRuleDecision)

        state.isOnBatteryPower = false
        state.isLowPowerModeEnabled = true
        let lowPower = evaluate(state: state, rules: rules, pauseInLowPowerMode: true)
        XCTAssertEqual(lowPower.action, .pause)
        XCTAssertEqual(lowPower.reason, .lowPowerMode)
        XCTAssertNil(lowPower.applicationRuleDecision)
    }

    func testNoMatchingRulePreservesExistingFullscreenPolicy() {
        let rule = ApplicationRule(
            bundleIdentifier: "com.example.Other",
            condition: .isRunning,
            action: .keepRunning
        )
        let state = stateForMatchingApplication(isAnotherApplicationFullscreen: true)

        let decision = evaluate(
            state: state,
            rules: ApplicationRuleSet(rules: [rule]),
            fullscreenBehavior: .stopAndRelease
        )

        XCTAssertEqual(decision.action, .stopAndRelease)
        XCTAssertEqual(decision.reason, .fullscreenApplication)
    }

    @MainActor
    func testMonitorRefreshesInjectedApplicationSnapshotAndRuleChanges() {
        let pauseRule = makeRule(condition: .isRunning, action: .pause)
        let snapshotBox = ApplicationSnapshotBox(
            ApplicationPlaybackSnapshot(
                ruleState: stateForMatchingApplication().applicationRuleState,
                isFrontmostApplicationFullscreen: false
            )
        )
        let recorder = PlaybackDecisionRecorder()
        let monitor = PlaybackPolicyMonitor(
            preferences: PlaybackPreferences(
                fullscreenBehavior: .keepRunning,
                pauseOnBattery: false,
                pauseInLowPowerMode: false
            ),
            applicationRules: ApplicationRuleSet(rules: [pauseRule]),
            pollingInterval: 3_600,
            applicationSnapshotProvider: { snapshotBox.value },
            decisionHandler: { recorder.decisions.append($0) }
        )

        monitor.start()
        XCTAssertEqual(monitor.decision.action, .pause)
        XCTAssertEqual(monitor.decision.reason, .applicationRule)

        let stopRule = makeRule(condition: .isRunning, action: .stopAndRelease)
        monitor.updateApplicationRules(ApplicationRuleSet(rules: [stopRule]))
        XCTAssertEqual(monitor.decision.action, .stopAndRelease)
        XCTAssertEqual(
            monitor.decision.applicationRuleDecision?.matchedRuleID,
            stopRule.id
        )

        snapshotBox.value = .empty
        monitor.refresh()
        XCTAssertEqual(monitor.decision.action, .play)
        XCTAssertEqual(monitor.decision.reason, .normalPlayback)
        XCTAssertGreaterThanOrEqual(recorder.decisions.count, 3)
        monitor.stop()
    }

    @MainActor
    func testMonitorClearsDesktopOcclusionOnLockAndRestoresItAfterUnlock() {
        let snapshotBox = ApplicationSnapshotBox(
            ApplicationPlaybackSnapshot(
                ruleState: ApplicationRuleState(),
                isAnyOtherApplicationVisible: true,
                isFrontmostApplicationFullscreen: false,
                displayCoverages: [
                    DisplayWindowCoverage(
                        displayID: 1,
                        displayName: "Studio Display",
                        coveredFraction: 0.8
                    ),
                ]
            )
        )
        let monitor = PlaybackPolicyMonitor(
            preferences: PlaybackPreferences(
                visibleApplicationBehavior: .pause,
                batteryPowerBehavior: .keepRunning,
                lowPowerModeBehavior: .keepRunning
            ),
            pollingInterval: 3_600,
            applicationSnapshotProvider: { snapshotBox.value },
            audioActivityProvider: { false }
        )

        monitor.start()
        XCTAssertEqual(monitor.decision.reason, .visibleApplication)

        monitor.setScreenLocked(true)
        XCTAssertTrue(monitor.state.isScreenLocked)
        XCTAssertFalse(monitor.state.isAnotherApplicationVisible)
        XCTAssertTrue(monitor.state.displayWindowCoverages.isEmpty)
        XCTAssertEqual(monitor.decision.action, .play)
        XCTAssertTrue(monitor.decision.isScreenLocked)

        monitor.setUserSessionActive(false)
        XCTAssertTrue(monitor.state.isScreenLocked)
        XCTAssertEqual(monitor.decision.reason, .inactiveUserSession)
        XCTAssertEqual(monitor.decision.action, .stopAndRelease)

        monitor.setScreenLocked(false)
        XCTAssertEqual(monitor.decision.reason, .inactiveUserSession)
        XCTAssertTrue(monitor.state.displayWindowCoverages.isEmpty)

        monitor.setUserSessionActive(true)
        XCTAssertFalse(monitor.state.isScreenLocked)
        XCTAssertTrue(monitor.state.isAnotherApplicationVisible)
        XCTAssertEqual(monitor.state.displayWindowCoverages.first?.coveredPercent, 80)
        XCTAssertEqual(monitor.decision.reason, .visibleApplication)
        monitor.stop()
    }

    @MainActor
    func testStoreRuleEditsPersistAndReload() async throws {
        try await withTemporaryDirectory { directory in
            let persistence = ApplicationRulesPersistence(
                fileURL: directory.appendingPathComponent("application-rules.json")
            )
            let propertyPersistence = WallpaperPropertyPersistence(
                fileURL: directory.appendingPathComponent("wallpaper-properties.json")
            )
            let suiteName = "KEIRA.ApplicationRulesTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let store = WallpaperStore(
                settings: UserSettings(defaults: defaults),
                propertyPersistence: propertyPersistence,
                applicationRulesPersistence: persistence
            )
            let id = try XCTUnwrap(
                store.addApplicationRule(bundleIdentifier: bundleIdentifier)
            )
            var rule = try XCTUnwrap(store.applicationRules.rules.first)
            rule.condition = .isFocused
            rule.action = .stopAndRelease
            rule.priority = 42
            XCTAssertTrue(store.updateApplicationRule(rule))

            try await Task.sleep(for: .milliseconds(650))
            let saved = try persistence.load()
            XCTAssertEqual(saved.rules.count, 1)
            XCTAssertEqual(saved.rules[0].id, id)
            XCTAssertEqual(saved.rules[0].condition, .isFocused)
            XCTAssertEqual(saved.rules[0].action, .stopAndRelease)
            XCTAssertEqual(saved.rules[0].priority, 42)

            store.removeApplicationRule(id: id)
            try await Task.sleep(for: .milliseconds(650))
            XCTAssertEqual(try persistence.load(), .empty)
        }
    }

    private let bundleIdentifier = "com.example.game"

    private func makeRule(
        condition: ApplicationRuleCondition,
        action: ApplicationRuleAction
    ) -> ApplicationRule {
        ApplicationRule(
            bundleIdentifier: bundleIdentifier,
            condition: condition,
            action: action
        )
    }

    private func stateForMatchingApplication(
        isFocused: Bool = false,
        isFullscreen: Bool = false,
        isAnotherApplicationFullscreen: Bool = false
    ) -> PlaybackPolicyState {
        PlaybackPolicyState(
            isAnotherApplicationFullscreen: isAnotherApplicationFullscreen,
            applicationRuleState: ApplicationRuleState(applications: [
                ApplicationActivity(
                    bundleIdentifier: bundleIdentifier,
                    isRunning: true,
                    isFocused: isFocused,
                    isFullscreen: isFullscreen
                ),
            ])
        )
    }

    private func evaluate(
        state: PlaybackPolicyState,
        rules: ApplicationRuleSet,
        fullscreenBehavior: FullscreenPlaybackBehavior = .pause,
        pauseOnBattery: Bool = true,
        pauseInLowPowerMode: Bool = true
    ) -> PlaybackPolicyDecision {
        PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: PlaybackPreferences(
                fullscreenBehavior: fullscreenBehavior,
                pauseOnBattery: pauseOnBattery,
                pauseInLowPowerMode: pauseInLowPowerMode
            ),
            applicationRules: rules
        )
    }
}

@MainActor
private final class ApplicationSnapshotBox {
    var value: ApplicationPlaybackSnapshot

    init(_ value: ApplicationPlaybackSnapshot) {
        self.value = value
    }
}

@MainActor
private final class PlaybackDecisionRecorder {
    var decisions: [PlaybackPolicyDecision] = []
}
