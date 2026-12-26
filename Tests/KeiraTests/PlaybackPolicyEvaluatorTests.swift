import XCTest
@testable import Keira

final class PlaybackPolicyEvaluatorTests: XCTestCase {
    @MainActor
    func testWallpaperAudioDoesNotTriggerAnotherAppRule() {
        for id in ["com.keiraengine.keira", "com.keiraengine.keira.scene-renderer",
                   "com.keiraengine.keira.wallpaper-extension"] {
            XCTAssertTrue(ApplicationAudioActivityProvider.isWallpaperOutput(bundleIdentifier: id, localizedName: nil))
        }
        for name in ["Keira Graphics and Media", "Graphismes et médias de KEIRA"] {
            XCTAssertTrue(ApplicationAudioActivityProvider.isWallpaperOutput(
                bundleIdentifier: "com.apple.WebKit.GPU", localizedName: name))
        }
        for name in ["Safari Graphics and Media", "KeiraMusic Graphics and Media", nil] {
            XCTAssertFalse(ApplicationAudioActivityProvider.isWallpaperOutput(
                bundleIdentifier: "com.apple.WebKit.GPU", localizedName: name))
        }
        XCTAssertFalse(ApplicationAudioActivityProvider.isWallpaperOutput(
            bundleIdentifier: "com.apple.Music", localizedName: "KEIRA"))
    }

    @MainActor
    func testMissedSessionEventsAndDelayedLockSnapshot() {
        let monitor = PlaybackPolicyMonitor()
        monitor.setScreenLocked(true)
        monitor.reconcileSession(active: true, locked: nil)
        XCTAssertTrue(monitor.state.isScreenLocked)
        monitor.reconcileSession(active: true, locked: true)
        monitor.reconcileSession(active: false, locked: nil)
        XCTAssertFalse(monitor.state.isUserSessionActive)
        monitor.reconcileSession(active: true, locked: nil)
        XCTAssertFalse(monitor.state.isScreenLocked)
        monitor.reconcileSession(active: true, locked: true)
        monitor.refresh()
        XCTAssertTrue(monitor.decision.isScreenLocked)
        monitor.setManuallyPaused(true)
        XCTAssertEqual(monitor.decision.action, .pause)
    }

    func testActiveDefaultsPlayAtThirtyFPSAndHighQuality() {
        let decision = evaluate()

        XCTAssertEqual(decision.action, .play)
        XCTAssertEqual(decision.reason, .normalPlayback)
        XCTAssertEqual(decision.frameRate, .fps30)
        XCTAssertEqual(decision.targetFramesPerSecond, 30)
        XCTAssertEqual(decision.quality, .high)
    }

    func testFrameRateAndQualityPresetsAreDeliberatelyBounded() {
        XCTAssertEqual(PlaybackFrameRate.allCases.map(\.framesPerSecond), [15, 30, 60, 120])
        XCTAssertEqual(PlaybackQuality.allCases, [.low, .medium, .high, .ultra])
    }

    func testFullscreenBehaviorSupportsKeepPauseAndStop() {
        let state = PlaybackPolicyState(isAnotherApplicationFullscreen: true)

        XCTAssertEqual(
            evaluate(state: state, fullscreenBehavior: .keepRunning).action,
            .play
        )
        XCTAssertEqual(
            evaluate(state: state, fullscreenBehavior: .pause).action,
            .pause
        )
        XCTAssertEqual(
            evaluate(state: state, fullscreenBehavior: .mute).action,
            .mute
        )
        XCTAssertEqual(
            evaluate(state: state, fullscreenBehavior: .stopAndRelease).action,
            .stopAndRelease
        )
    }

    func testVisibleAndAudioConditionsUseTheirIndependentActions() {
        let visible = PlaybackPolicyEvaluator.evaluate(
            state: PlaybackPolicyState(isAnotherApplicationVisible: true),
            preferences: PlaybackPreferences(visibleApplicationBehavior: .mute)
        )
        XCTAssertEqual(visible.action, .mute)
        XCTAssertEqual(visible.reason, .visibleApplication)

        let audio = PlaybackPolicyEvaluator.evaluate(
            state: PlaybackPolicyState(isAnotherApplicationPlayingAudio: true),
            preferences: PlaybackPreferences(audioPlayingBehavior: .pause)
        )
        XCTAssertEqual(audio.action, .pause)
        XCTAssertEqual(audio.reason, .applicationAudio)
    }

    func testPauseFromVisibleApplicationWinsOverSimultaneousAudioMute() {
        let state = PlaybackPolicyState(
            isAnotherApplicationVisible: true,
            displayWindowCoverages: [
                DisplayWindowCoverage(
                    displayID: 1,
                    displayName: "Built-in Retina Display",
                    coveredFraction: 0.97
                ),
            ],
            isAnotherApplicationPlayingAudio: true
        )
        let decision = PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: PlaybackPreferences(
                visibleApplicationBehavior: .pause,
                windowCoverageThresholdPercent: 50,
                audioPlayingBehavior: .mute,
                batteryPowerBehavior: .keepRunning,
                lowPowerModeBehavior: .keepRunning
            )
        )

        XCTAssertEqual(decision.action, .pause)
        XCTAssertEqual(decision.reason, .visibleApplication)
    }

    func testEnergyPauseWinsOverSimultaneousApplicationMute() {
        let state = PlaybackPolicyState(
            isAnotherApplicationPlayingAudio: true,
            isLowPowerModeEnabled: true
        )
        let decision = PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: PlaybackPreferences(
                audioPlayingBehavior: .mute,
                batteryPowerBehavior: .keepRunning,
                lowPowerModeBehavior: .pause
            )
        )

        XCTAssertEqual(decision.action, .pause)
        XCTAssertEqual(decision.reason, .lowPowerMode)
    }

    func testLowBatteryRuleAppliesAtThresholdAndOnlyOnBattery() {
        let preferences = PlaybackPreferences(
            batteryPowerBehavior: .keepRunning,
            lowBatteryRule: .init(behavior: .pause, threshold: .percent20)
        )
        var state = PlaybackPolicyState(isOnBatteryPower: true, batteryChargePercent: 20.01)
        XCTAssertEqual(PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences).action, .play)

        state.batteryChargePercent = 20
        let decision = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(decision.action, .pause)
        XCTAssertEqual(decision.reason, .lowBattery)

        state.isOnBatteryPower = false
        XCTAssertEqual(PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences).action, .play)

        state.isOnBatteryPower = true
        state.batteryChargePercent = nil
        XCTAssertEqual(PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences).action, .play)
    }

    func testLowBatteryRuleComposesWithExistingCapsAndPause() {
        let preferences = PlaybackPreferences(
            batteryPowerBehavior: .mute,
            batteryRenderLimits: BatteryRenderLimits(),
            lowBatteryRule: .init(behavior: .stopAndRelease, threshold: .percent30)
        )
        var state = PlaybackPolicyState(isOnBatteryPower: true, batteryChargePercent: 24)
        let decision = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(decision.action, .stopAndRelease)
        XCTAssertEqual(decision.reason, .lowBattery)
        XCTAssertEqual(decision.batteryRenderLimits, BatteryRenderLimits())

        state.isManuallyPaused = true
        XCTAssertEqual(
            PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences).reason,
            .manualPause
        )
    }

    func testVisibleApplicationActionUsesPerDisplayCoverageThreshold() {
        let state = PlaybackPolicyState(
            isAnotherApplicationVisible: true,
            displayWindowCoverages: [
                DisplayWindowCoverage(
                    displayID: 1,
                    displayName: "Studio Display",
                    coveredFraction: 0.59
                ),
                DisplayWindowCoverage(
                    displayID: 2,
                    displayName: "Side Display",
                    coveredFraction: 0.35
                ),
            ]
        )
        var preferences = PlaybackPreferences(
            visibleApplicationBehavior: .pause,
            windowCoverageThresholdPercent: 60,
            batteryPowerBehavior: .keepRunning,
            lowPowerModeBehavior: .keepRunning
        )

        XCTAssertEqual(
            PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences).action,
            .play
        )

        preferences.windowCoverageThresholdPercent = 59
        let thresholdMet = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(thresholdMet.action, .pause)
        XCTAssertEqual(thresholdMet.reason, .visibleApplication)
        XCTAssertTrue(thresholdMet.isAnotherApplicationVisible)
    }

    func testCoverageActionAppliesOnlyToDisplaysThatReachThreshold() {
        let state = PlaybackPolicyState(
            displayWindowCoverages: [
                DisplayWindowCoverage(displayID: 1, displayName: "Main", coveredFraction: 0.2),
                DisplayWindowCoverage(displayID: 2, displayName: "Projector", coveredFraction: 0.8),
            ]
        )
        let decision = PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: PlaybackPreferences(
                visibleApplicationBehavior: .mute,
                windowCoverageThresholdPercent: 75
            )
        )

        XCTAssertEqual(decision.action, .mute)
        XCTAssertEqual(decision.reason, .visibleApplication)
        XCTAssertEqual(decision.defaultAction, .play)
        XCTAssertEqual(decision.action(forDisplayID: 1), .play)
        XCTAssertEqual(decision.action(forDisplayID: 2), .mute)
        XCTAssertEqual(decision.coveredDisplayIDs, [2])
        XCTAssertFalse(decision.isCoveredByAnotherApplication(displayID: 1))
        XCTAssertTrue(decision.isCoveredByAnotherApplication(displayID: 2))
    }

    func testFullscreenActionAppliesOnlyToItsDisplay() {
        let state = PlaybackPolicyState(
            displayWindowCoverages: [
                DisplayWindowCoverage(
                    displayID: 1,
                    displayName: "Main",
                    coveredFraction: 1,
                    isFullscreen: true
                ),
                DisplayWindowCoverage(
                    displayID: 2,
                    displayName: "Projector",
                    coveredFraction: 0
                ),
            ],
            isAnotherApplicationFullscreen: true
        )
        let decision = PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: PlaybackPreferences(
                visibleApplicationBehavior: .keepRunning,
                fullscreenApplicationBehavior: .pause,
                batteryPowerBehavior: .keepRunning,
                lowPowerModeBehavior: .keepRunning
            )
        )

        XCTAssertEqual(decision.action, .pause)
        XCTAssertEqual(decision.reason, .fullscreenApplication)
        XCTAssertEqual(decision.action(forDisplayID: 1), .pause)
        XCTAssertEqual(decision.action(forDisplayID: 2), .play)
    }

    func testGlobalEnergyPolicyStillAppliesToEveryDisplay() {
        let state = PlaybackPolicyState(
            displayWindowCoverages: [
                DisplayWindowCoverage(displayID: 1, displayName: "Main", coveredFraction: 0.9),
                DisplayWindowCoverage(displayID: 2, displayName: "Projector", coveredFraction: 0),
            ],
            isLowPowerModeEnabled: true
        )
        let decision = PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: PlaybackPreferences(
                visibleApplicationBehavior: .mute,
                windowCoverageThresholdPercent: 50,
                batteryPowerBehavior: .keepRunning,
                lowPowerModeBehavior: .pause
            )
        )

        XCTAssertEqual(decision.defaultAction, .pause)
        XCTAssertEqual(decision.action(forDisplayID: 1), .pause)
        XCTAssertEqual(decision.action(forDisplayID: 2), .pause)
    }

    func testLockScreenIgnoresDesktopApplicationStateAndCarriesPresentationContext() {
        let rule = ApplicationRule(
            bundleIdentifier: "com.example.covering-app",
            condition: .isRunning,
            action: .stopAndRelease
        )
        let state = PlaybackPolicyState(
            isScreenLocked: true,
            isAnotherApplicationVisible: true,
            isAnotherApplicationFullscreen: true,
            isAnotherApplicationPlayingAudio: true,
            applicationRuleState: ApplicationRuleState(applications: [
                ApplicationActivity(
                    bundleIdentifier: rule.bundleIdentifier,
                    isRunning: true,
                    isFocused: true,
                    isFullscreen: true
                ),
            ])
        )
        let preferences = PlaybackPreferences(
            visibleApplicationBehavior: .pause,
            fullscreenApplicationBehavior: .stopAndRelease,
            audioPlayingBehavior: .pause,
            batteryPowerBehavior: .keepRunning,
            lowPowerModeBehavior: .keepRunning
        )

        let decision = PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: preferences,
            applicationRules: ApplicationRuleSet(rules: [rule])
        )

        XCTAssertEqual(decision.action, .play)
        XCTAssertEqual(decision.reason, .normalPlayback)
        XCTAssertTrue(decision.isScreenLocked)
        XCTAssertFalse(decision.isAnotherApplicationVisible)
        XCTAssertNil(decision.applicationRuleDecision)
    }

    func testLockScreenStillHonorsUserAndEnergySafetyPolicies() {
        var state = PlaybackPolicyState(isScreenLocked: true, isOnBatteryPower: true)
        XCTAssertEqual(evaluate(state: state, pauseOnBattery: true).reason, .batteryPower)

        state.isManuallyPaused = true
        XCTAssertEqual(evaluate(state: state).reason, .manualPause)

        state.isSystemSleeping = true
        XCTAssertEqual(evaluate(state: state).reason, .systemSleep)
    }

    func testDisplaySleepUsesConfiguredActionButSystemSleepAlwaysReleases() {
        let displayState = PlaybackPolicyState(isDisplaySleeping: true)
        let mutedDisplay = PlaybackPolicyEvaluator.evaluate(
            state: displayState,
            preferences: PlaybackPreferences(displaySleepBehavior: .mute)
        )
        XCTAssertEqual(mutedDisplay.action, .mute)
        XCTAssertEqual(mutedDisplay.reason, .displaySleep)

        let systemSleep = PlaybackPolicyEvaluator.evaluate(
            state: PlaybackPolicyState(isSystemSleeping: true),
            preferences: PlaybackPreferences(displaySleepBehavior: .keepRunning)
        )
        XCTAssertEqual(systemSleep.action, .stopAndRelease)
        XCTAssertEqual(systemSleep.reason, .systemSleep)
    }

    func testBatteryPowerPausesOnlyWhenEnabled() {
        let state = PlaybackPolicyState(isOnBatteryPower: true)

        XCTAssertEqual(evaluate(state: state, pauseOnBattery: true).action, .pause)
        XCTAssertEqual(evaluate(state: state, pauseOnBattery: true).reason, .batteryPower)
        XCTAssertEqual(evaluate(state: state, pauseOnBattery: false).action, .play)
    }

    func testOptInBatteryLimitsCapRenderingAndRestoreACPreferences() {
        let limits = BatteryRenderLimits(frameRate: .fps15, resolutionScale: .twoThirds)
        let preferences = PlaybackPreferences(
            visibleApplicationBehavior: .pause,
            batteryPowerBehavior: .keepRunning,
            frameRate: .fps60,
            quality: .ultra,
            batteryRenderLimits: limits
        )
        var state = PlaybackPolicyState(
            displayWindowCoverages: [
                DisplayWindowCoverage(displayID: 1, displayName: "Built-in", coveredFraction: 1),
                DisplayWindowCoverage(displayID: 2, displayName: "External", coveredFraction: 0),
            ],
            isOnBatteryPower: true
        )
        let onBattery = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(onBattery.action(forDisplayID: 1), .pause)
        XCTAssertEqual(onBattery.action(forDisplayID: 2), .play)
        XCTAssertEqual(onBattery.frameRate, .fps15)
        XCTAssertEqual(onBattery.quality, .ultra)
        XCTAssertEqual(onBattery.batteryRenderLimits, limits)
        XCTAssertEqual(limits.limitResolution(.half), .half)
        XCTAssertEqual(limits.limitResolution(.automatic), .twoThirds)

        state.isOnBatteryPower = false
        let onAC = PlaybackPolicyEvaluator.evaluate(state: state, preferences: preferences)
        XCTAssertEqual(onAC.frameRate, .fps60)
        XCTAssertNil(onAC.batteryRenderLimits)
    }

    func testLowPowerModePausesOnlyWhenEnabled() {
        let state = PlaybackPolicyState(isLowPowerModeEnabled: true)

        XCTAssertEqual(evaluate(state: state, pauseInLowPowerMode: true).action, .pause)
        XCTAssertEqual(evaluate(state: state, pauseInLowPowerMode: true).reason, .lowPowerMode)
        XCTAssertEqual(evaluate(state: state, pauseInLowPowerMode: false).action, .play)
    }

    func testDisplayAndSystemSleepAlwaysStopAndRelease() {
        let displaySleep = evaluate(
            state: PlaybackPolicyState(isDisplaySleeping: true)
        )
        let systemSleep = evaluate(
            state: PlaybackPolicyState(isSystemSleeping: true)
        )

        XCTAssertEqual(displaySleep.action, .stopAndRelease)
        XCTAssertEqual(displaySleep.reason, .displaySleep)
        XCTAssertEqual(systemSleep.action, .stopAndRelease)
        XCTAssertEqual(systemSleep.reason, .systemSleep)
    }

    func testManualPauseHasPriorityOverAutomaticPolicies() {
        let state = PlaybackPolicyState(
            isManuallyPaused: true,
            isAnotherApplicationFullscreen: true,
            isOnBatteryPower: true
        )
        let decision = evaluate(
            state: state,
            fullscreenBehavior: .stopAndRelease,
            pauseOnBattery: true
        )

        XCTAssertEqual(decision.action, .pause)
        XCTAssertEqual(decision.reason, .manualPause)
    }

    func testSleepAndInactiveSessionReleaseResourcesButManualPauseRemainsLatched() {
        var state = PlaybackPolicyState(
            isManuallyPaused: true,
            isSystemSleeping: true
        )

        XCTAssertEqual(evaluate(state: state).action, .stopAndRelease)

        state.isSystemSleeping = false
        state.isDisplaySleeping = true
        XCTAssertEqual(evaluate(state: state).reason, .displaySleep)
        XCTAssertEqual(evaluate(state: state).action, .stopAndRelease)

        state.isDisplaySleeping = false
        state.isUserSessionActive = false
        XCTAssertEqual(evaluate(state: state).reason, .inactiveUserSession)
        XCTAssertEqual(evaluate(state: state).action, .stopAndRelease)

        state.isUserSessionActive = true
        let afterWake = evaluate(state: state)
        XCTAssertEqual(afterWake.action, .pause)
        XCTAssertEqual(afterWake.reason, .manualPause)
    }

    func testConfiguredFrameRateAndQualityAreIncludedInEveryDecision() {
        let preferences = PlaybackPreferences(
            fullscreenBehavior: .pause,
            pauseOnBattery: true,
            frameRate: .fps60,
            quality: .ultra
        )
        let state = PlaybackPolicyState(isAnotherApplicationFullscreen: true)

        let decision = PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: preferences
        )

        XCTAssertEqual(decision.action, .pause)
        XCTAssertEqual(decision.frameRate, .fps60)
        XCTAssertEqual(decision.targetFramesPerSecond, 60)
        XCTAssertEqual(decision.quality, .ultra)
    }

    private func evaluate(
        state: PlaybackPolicyState = PlaybackPolicyState(),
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
            )
        )
    }
}
