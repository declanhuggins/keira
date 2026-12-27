import Foundation

/// The renderer action selected by the playback policy.
enum PlaybackPolicyAction: String, Codable, CaseIterable, Sendable {
    case play
    case mute
    case pause
    case stopAndRelease
}

/// Frame-rate caps intentionally offered as a small set of efficient presets.
enum PlaybackFrameRate: Int, Codable, CaseIterable, Sendable {
    case fps15 = 15
    case fps30 = 30
    case fps60 = 60
    case fps120 = 120

    var framesPerSecond: Int { rawValue }
}

struct BatteryRenderLimits: Codable, Equatable, Sendable {
    var frameRate: PlaybackFrameRate = .fps15
    var resolutionScale: RenderResolutionScale = .half

    func limitFrameRate(_ framesPerSecond: Int) -> Int {
        min(framesPerSecond, frameRate.framesPerSecond)
    }

    func limitResolution(_ scale: RenderResolutionScale) -> RenderResolutionScale {
        guard resolutionScale != .automatic, resolutionScale.factor < scale.factor else {
            return scale
        }
        return resolutionScale
    }
}

struct LowBatteryPlaybackRule: Codable, Equatable, Sendable {
    enum Threshold: Int, Codable, CaseIterable, Sendable {
        case percent10 = 10
        case percent20 = 20
        case percent30 = 30
    }

    var behavior: AutomaticPlaybackBehavior = .keepRunning
    var threshold: Threshold = .percent20
}

/// A renderer-independent quality tier.
///
/// Each renderer maps this value to its own texture, antialiasing, and effect
/// settings. Keeping the tier renderer-independent prevents the monitor from
/// needing to understand individual rendering backends.
enum PlaybackQuality: String, Codable, CaseIterable, Sendable {
    case low
    case medium
    case high
    case ultra
}

enum SceneAntiAliasing: Int, Codable, CaseIterable, Sendable {
    case off = 1
    case msaa2x = 2
    case msaa4x = 4
    case msaa8x = 8

    var sampleCount: Int { rawValue }
}

enum SceneTextureQuality: String, Codable, CaseIterable, Sendable {
    case low
    case medium
    case high
    case ultra

    /// Maximum decoded dimension requested from the provider. The provider
    /// still rejects textures beyond Metal's device limit.
    var maximumDimension: Int {
        switch self {
        case .low: 2_048
        case .medium: 4_096
        case .high: 8_192
        case .ultra: 16_384
        }
    }
}

/// Renderer-specific switches that map to real Scene graph and Metal work.
struct SceneQualityOptions: Codable, Equatable, Sendable {
    var antiAliasing: SceneAntiAliasing = .off
    var postProcessing = true
    var textureQuality: SceneTextureQuality = .high
    var shadows = true
    var volumetricLighting = true
    var reflections = true
}

/// User-controlled inputs to the performance policy.
struct PlaybackPreferences: Codable, Equatable, Sendable {
    var visibleApplicationBehavior: AutomaticPlaybackBehavior
    var windowCoverageThresholdPercent: Int
    var fullscreenApplicationBehavior: AutomaticPlaybackBehavior
    var audioPlayingBehavior: AutomaticPlaybackBehavior
    var batteryPowerBehavior: AutomaticPlaybackBehavior
    var lowPowerModeBehavior: AutomaticPlaybackBehavior
    var displaySleepBehavior: AutomaticPlaybackBehavior
    var frameRate: PlaybackFrameRate
    var quality: PlaybackQuality
    var batteryRenderLimits: BatteryRenderLimits?
    var thermalRenderLimits: BatteryRenderLimits?
    var lowBatteryRule: LowBatteryPlaybackRule?

    init(
        visibleApplicationBehavior: AutomaticPlaybackBehavior = .pause,
        windowCoverageThresholdPercent: Int = 60,
        fullscreenApplicationBehavior: AutomaticPlaybackBehavior = .pause,
        audioPlayingBehavior: AutomaticPlaybackBehavior = .keepRunning,
        batteryPowerBehavior: AutomaticPlaybackBehavior = .keepRunning,
        lowPowerModeBehavior: AutomaticPlaybackBehavior = .pause,
        displaySleepBehavior: AutomaticPlaybackBehavior = .stopAndRelease,
        frameRate: PlaybackFrameRate = .fps30,
        quality: PlaybackQuality = .high,
        batteryRenderLimits: BatteryRenderLimits? = nil,
        thermalRenderLimits: BatteryRenderLimits? = nil,
        lowBatteryRule: LowBatteryPlaybackRule? = nil
    ) {
        self.visibleApplicationBehavior = visibleApplicationBehavior
        self.windowCoverageThresholdPercent = min(max(windowCoverageThresholdPercent, 1), 100)
        self.fullscreenApplicationBehavior = fullscreenApplicationBehavior
        self.audioPlayingBehavior = audioPlayingBehavior
        self.batteryPowerBehavior = batteryPowerBehavior
        self.lowPowerModeBehavior = lowPowerModeBehavior
        self.displaySleepBehavior = displaySleepBehavior
        self.frameRate = frameRate
        self.quality = quality
        self.batteryRenderLimits = batteryRenderLimits
        self.thermalRenderLimits = thermalRenderLimits
        self.lowBatteryRule = lowBatteryRule
    }

    /// Compatibility initializer for callers using Keira's original three
    /// automatic-playback settings.
    init(
        fullscreenBehavior: FullscreenPlaybackBehavior,
        pauseOnBattery: Bool = false,
        pauseInLowPowerMode: Bool = true,
        frameRate: PlaybackFrameRate = .fps30,
        quality: PlaybackQuality = .high
    ) {
        self.init(
            fullscreenApplicationBehavior: fullscreenBehavior,
            batteryPowerBehavior: pauseOnBattery ? .pause : .keepRunning,
            lowPowerModeBehavior: pauseInLowPowerMode ? .pause : .keepRunning,
            frameRate: frameRate,
            quality: quality
        )
    }
}

/// Environment and user state consumed by the pure policy evaluator.
struct PlaybackPolicyState: Equatable, Sendable {
    var isManuallyPaused: Bool
    var isSystemSleeping: Bool
    var isDisplaySleeping: Bool
    var isUserSessionActive: Bool
    var isScreenLocked: Bool
    var isAnotherApplicationVisible: Bool
    var displayWindowCoverages: [DisplayWindowCoverage]
    var isAnotherApplicationFullscreen: Bool
    var isAnotherApplicationPlayingAudio: Bool
    var isOnBatteryPower: Bool
    var batteryChargePercent: Double?
    var thermalLevel = ThermalRenderBudget.Level.normal
    var isLowPowerModeEnabled: Bool
    var applicationRuleState: ApplicationRuleState

    init(
        isManuallyPaused: Bool = false,
        isSystemSleeping: Bool = false,
        isDisplaySleeping: Bool = false,
        isUserSessionActive: Bool = true,
        isScreenLocked: Bool = false,
        isAnotherApplicationVisible: Bool = false,
        displayWindowCoverages: [DisplayWindowCoverage] = [],
        isAnotherApplicationFullscreen: Bool = false,
        isAnotherApplicationPlayingAudio: Bool = false,
        isOnBatteryPower: Bool = false,
        batteryChargePercent: Double? = nil,
        isLowPowerModeEnabled: Bool = false,
        applicationRuleState: ApplicationRuleState = ApplicationRuleState()
    ) {
        self.isManuallyPaused = isManuallyPaused
        self.isSystemSleeping = isSystemSleeping
        self.isDisplaySleeping = isDisplaySleeping
        self.isUserSessionActive = isUserSessionActive
        self.isScreenLocked = isScreenLocked
        self.isAnotherApplicationVisible = isAnotherApplicationVisible
        self.displayWindowCoverages = displayWindowCoverages
        self.isAnotherApplicationFullscreen = isAnotherApplicationFullscreen
        self.isAnotherApplicationPlayingAudio = isAnotherApplicationPlayingAudio
        self.isOnBatteryPower = isOnBatteryPower
        self.batteryChargePercent = batteryChargePercent
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.applicationRuleState = applicationRuleState
    }
}

/// The dominant reason for the selected renderer action.
enum PlaybackPolicyReason: String, Codable, CaseIterable, Sendable {
    case normalPlayback
    case manualPause
    case systemSleep
    case displaySleep
    case inactiveUserSession
    case visibleApplication
    case fullscreenApplication
    case applicationAudio
    case batteryPower
    case lowBattery
    case lowPowerMode
    case applicationRule
}

/// A complete, immutable renderer instruction.
struct PlaybackPolicyDecision: Equatable, Sendable {
    /// Most restrictive action across all displays. This remains the status
    /// summary and is the only meaningful action for a spanned wallpaper.
    let action: PlaybackPolicyAction
    let reason: PlaybackPolicyReason
    /// Action requested by policies that are not tied to one display.
    let defaultAction: PlaybackPolicyAction
    /// Exact actions for displays present in the latest WindowServer snapshot.
    let displayActions: [UInt32: PlaybackPolicyAction]
    /// Displays whose ordinary-window coverage crossed the configured threshold.
    let coveredDisplayIDs: Set<UInt32>
    let frameRate: PlaybackFrameRate
    let quality: PlaybackQuality
    let batteryRenderLimits: BatteryRenderLimits?
    let applicationRuleDecision: ApplicationRuleDecision?
    /// Presentation context carried to renderer and native-host bridges. These
    /// are metadata, not additional policy inputs.
    let isScreenLocked: Bool
    let isAnotherApplicationVisible: Bool

    var isForced = false

    var canForcePlay: Bool {
        guard !isScreenLocked, action != .play else { return false }
        switch reason {
        case .visibleApplication, .fullscreenApplication, .applicationAudio, .applicationRule,
             .batteryPower, .lowPowerMode, .lowBattery:
            return true
        case .manualPause, .systemSleep, .displaySleep, .inactiveUserSession, .normalPlayback:
            return false
        }
    }

    var targetFramesPerSecond: Int { frameRate.framesPerSecond }

    func action(forDisplayID displayID: UInt32) -> PlaybackPolicyAction {
        displayActions[displayID] ?? defaultAction
    }

    func isCoveredByAnotherApplication(displayID: UInt32) -> Bool {
        // Injected and compatibility snapshots do not always include display
        // geometry. Preserve their established global boolean behavior.
        guard !displayActions.isEmpty else { return isAnotherApplicationVisible }
        return coveredDisplayIDs.contains(displayID)
    }
}

/// Pure policy logic, separated from AppKit observation for deterministic tests.
struct PlaybackPolicyEvaluator: Sendable {
    static func evaluate(
        state: PlaybackPolicyState,
        preferences: PlaybackPreferences,
        applicationRules: ApplicationRuleSet = .empty
    ) -> PlaybackPolicyDecision {
        // Sleep is a hard resource-safety boundary. A manual pause remains
        // latched in state and becomes effective again immediately after wake.
        if state.isSystemSleeping {
            return decision(
                .stopAndRelease,
                because: .systemSleep,
                state: state,
                preferences: preferences
            )
        }

        if !state.isUserSessionActive {
            return decision(
                .stopAndRelease,
                because: .inactiveUserSession,
                state: state,
                preferences: preferences
            )
        }

        if state.isDisplaySleeping && preferences.displaySleepBehavior == .stopAndRelease {
            return decision(
                .stopAndRelease,
                because: .displaySleep,
                state: state,
                preferences: preferences
            )
        }

        // Manual pause wins over all automatic, non-sleep policies. This keeps
        // an environment change from unexpectedly resuming user-paused media.
        if state.isManuallyPaused {
            return decision(
                .pause,
                because: .manualPause,
                state: state,
                preferences: preferences
            )
        }

        var decisions: [PlaybackPolicyDecision] = []
        appendAutomaticDecision(
            preferences.displaySleepBehavior,
            when: state.isDisplaySleeping,
            because: .displaySleep,
            state: state,
            preferences: preferences,
            to: &decisions
        )

        // Desktop application visibility does not describe the secure screen.
        // Ignore stale WindowServer, audio, fullscreen, and app-rule state while
        // the Lock Screen owns presentation so an occluded desktop cannot pause it.
        if !state.isScreenLocked {
            let applicationRuleDecision = ApplicationRuleEvaluator.evaluate(
                rules: applicationRules,
                state: state.applicationRuleState
            )

            // App-specific rules override only generic application behavior. User
            // intent and energy safeguards remain authoritative.
            if let applicationRuleDecision {
                let action: PlaybackPolicyAction = switch applicationRuleDecision.action {
                case .keepRunning: .play
                case .mute: .mute
                case .pause: .pause
                case .stopAndRelease: .stopAndRelease
                }
                decisions.append(
                    decision(
                        action,
                        because: .applicationRule,
                        state: state,
                        preferences: preferences,
                        applicationRuleDecision: applicationRuleDecision
                    )
                )
            } else {
                // A modern snapshot carries fullscreen scope per display. Keep
                // the legacy aggregate behavior only for injected snapshots or
                // callers that do not provide that geometry.
                let hasScopedFullscreenState = state.displayWindowCoverages.contains(
                    where: \.isFullscreen
                )
                if state.displayWindowCoverages.isEmpty
                    || (state.isAnotherApplicationFullscreen && !hasScopedFullscreenState) {
                    appendAutomaticDecision(
                        preferences.fullscreenApplicationBehavior,
                        when: state.isAnotherApplicationFullscreen,
                        because: .fullscreenApplication,
                        state: state,
                        preferences: preferences,
                        to: &decisions
                    )
                }
                appendAutomaticDecision(
                    preferences.audioPlayingBehavior,
                    when: state.isAnotherApplicationPlayingAudio,
                    because: .applicationAudio,
                    state: state,
                    preferences: preferences,
                    to: &decisions
                )
                if state.displayWindowCoverages.isEmpty {
                    appendAutomaticDecision(
                        preferences.visibleApplicationBehavior,
                        when: state.isAnotherApplicationVisible,
                        because: .visibleApplication,
                        state: state,
                        preferences: preferences,
                        to: &decisions
                    )
                }
            }
        }

        appendAutomaticDecision(
            preferences.batteryPowerBehavior,
            when: state.isOnBatteryPower,
            because: .batteryPower,
            state: state,
            preferences: preferences,
            to: &decisions
        )
        appendAutomaticDecision(
            preferences.lowPowerModeBehavior,
            when: state.isLowPowerModeEnabled,
            because: .lowPowerMode,
            state: state,
            preferences: preferences,
            to: &decisions
        )
        if let rule = preferences.lowBatteryRule,
           let charge = state.batteryChargePercent,
           state.isOnBatteryPower,
           (0...Double(rule.threshold.rawValue)).contains(charge),
           let lowBatteryDecision = automaticDecision(
                rule.behavior,
                because: .lowBattery,
                state: state,
                preferences: preferences
           ) {
            decisions.append(lowBatteryDecision)
        }

        let baseDecision = mostRestrictiveDecision(in: decisions) ?? decision(
            .play,
            because: .normalPlayback,
            state: state,
            preferences: preferences
        )

        guard !state.isScreenLocked,
              applicationRuleDecision(state: state, rules: applicationRules) == nil,
              !state.displayWindowCoverages.isEmpty else {
            return baseDecision
        }

        let threshold = Double(preferences.windowCoverageThresholdPercent) / 100
        var displayActions: [UInt32: PlaybackPolicyAction] = [:]
        var displayDecisions: [PlaybackPolicyDecision] = []
        for coverage in state.displayWindowCoverages {
            var localDecisions = [baseDecision]
            appendAutomaticDecision(
                preferences.fullscreenApplicationBehavior,
                when: coverage.isFullscreen,
                because: .fullscreenApplication,
                state: state,
                preferences: preferences,
                to: &localDecisions
            )
            appendAutomaticDecision(
                preferences.visibleApplicationBehavior,
                when: coverage.coveredFraction >= threshold,
                because: .visibleApplication,
                state: state,
                preferences: preferences,
                to: &localDecisions
            )
            let localDecision = mostRestrictiveDecision(in: localDecisions) ?? baseDecision
            displayActions[coverage.displayID] = localDecision.action
            displayDecisions.append(localDecision)
        }

        let summary = mostRestrictiveDecision(in: [baseDecision] + displayDecisions)
            ?? baseDecision
        return PlaybackPolicyDecision(
            action: summary.action,
            reason: summary.reason,
            defaultAction: baseDecision.action,
            displayActions: displayActions,
            coveredDisplayIDs: coveredDisplayIDs(state: state, preferences: preferences),
            frameRate: baseDecision.frameRate,
            quality: baseDecision.quality,
            batteryRenderLimits: baseDecision.batteryRenderLimits,
            applicationRuleDecision: summary.applicationRuleDecision,
            isScreenLocked: state.isScreenLocked,
            isAnotherApplicationVisible: meetsWindowCoverageThreshold(
                state: state,
                preferences: preferences
            )
        )
    }

    /// Preserve the observed display topology and battery render limits.
    static func forcedPlayback(state: PlaybackPolicyState, preferences: PlaybackPreferences) -> PlaybackPolicyDecision {
        var result = decision(.play, because: .normalPlayback, state: state, preferences: preferences)
        result.isForced = true
        return result
    }

    private static func automaticDecision(
        _ behavior: AutomaticPlaybackBehavior,
        because reason: PlaybackPolicyReason,
        state: PlaybackPolicyState,
        preferences: PlaybackPreferences
    ) -> PlaybackPolicyDecision? {
        switch behavior {
        case .keepRunning:
            nil
        case .mute:
            decision(.mute, because: reason, state: state, preferences: preferences)
        case .pause:
            decision(.pause, because: reason, state: state, preferences: preferences)
        case .stopAndRelease:
            decision(.stopAndRelease, because: reason, state: state, preferences: preferences)
        }
    }

    private static func appendAutomaticDecision(
        _ behavior: AutomaticPlaybackBehavior,
        when condition: Bool,
        because reason: PlaybackPolicyReason,
        state: PlaybackPolicyState,
        preferences: PlaybackPreferences,
        to decisions: inout [PlaybackPolicyDecision]
    ) {
        guard condition,
              let decision = automaticDecision(
                  behavior,
                  because: reason,
                  state: state,
                  preferences: preferences
              ) else { return }
        decisions.append(decision)
    }

    /// Multiple environment conditions can be true at once. The renderer must
    /// receive the most restrictive requested action so a mute transition can
    /// never resume a wallpaper that another active policy requires paused.
    private static func mostRestrictiveDecision(
        in decisions: [PlaybackPolicyDecision]
    ) -> PlaybackPolicyDecision? {
        decisions.max { actionPriority($0.action) < actionPriority($1.action) }
    }

    private static func actionPriority(_ action: PlaybackPolicyAction) -> Int {
        switch action {
        case .play: 0
        case .mute: 1
        case .pause: 2
        case .stopAndRelease: 3
        }
    }

    private static func meetsWindowCoverageThreshold(
        state: PlaybackPolicyState,
        preferences: PlaybackPreferences
    ) -> Bool {
        // Injected and legacy snapshots may not include display geometry. Keep
        // their established boolean semantics while production snapshots use
        // the precise per-display values.
        guard !state.displayWindowCoverages.isEmpty else {
            return state.isAnotherApplicationVisible
        }
        let threshold = Double(preferences.windowCoverageThresholdPercent) / 100
        return state.displayWindowCoverages.contains { $0.coveredFraction >= threshold }
    }

    private static func coveredDisplayIDs(
        state: PlaybackPolicyState,
        preferences: PlaybackPreferences
    ) -> Set<UInt32> {
        guard state.isUserSessionActive, !state.isScreenLocked else { return [] }
        let threshold = Double(preferences.windowCoverageThresholdPercent) / 100
        return Set(state.displayWindowCoverages.compactMap {
            $0.coveredFraction >= threshold ? $0.displayID : nil
        })
    }

    private static func applicationRuleDecision(
        state: PlaybackPolicyState,
        rules: ApplicationRuleSet
    ) -> ApplicationRuleDecision? {
        guard !state.isScreenLocked else { return nil }
        return ApplicationRuleEvaluator.evaluate(rules: rules, state: state.applicationRuleState)
    }

    private static func decision(
        _ action: PlaybackPolicyAction,
        because reason: PlaybackPolicyReason,
        state: PlaybackPolicyState,
        preferences: PlaybackPreferences,
        applicationRuleDecision: ApplicationRuleDecision? = nil
    ) -> PlaybackPolicyDecision {
        // The existing provider budget is a transport for both power and
        // thermal limits. Neither can raise the other or the selected quality.
        let battery = state.isOnBatteryPower ? preferences.batteryRenderLimits : nil
        let thermal = state.thermalLevel.limits(serious: preferences.thermalRenderLimits)
        let batteryRenderLimits = battery?.restricted(by: thermal) ?? thermal
        let effectiveFrameRate = batteryRenderLimits.map {
            $0.frameRate.rawValue < preferences.frameRate.rawValue ? $0.frameRate : preferences.frameRate
        } ?? preferences.frameRate
        return PlaybackPolicyDecision(
            action: action,
            reason: reason,
            defaultAction: action,
            displayActions: state.displayWindowCoverages.reduce(into: [:]) {
                $0[$1.displayID] = action
            },
            coveredDisplayIDs: coveredDisplayIDs(state: state, preferences: preferences),
            frameRate: effectiveFrameRate,
            quality: preferences.quality,
            batteryRenderLimits: batteryRenderLimits,
            applicationRuleDecision: applicationRuleDecision,
            isScreenLocked: state.isScreenLocked,
            isAnotherApplicationVisible:
                state.isUserSessionActive && !state.isScreenLocked
                    && meetsWindowCoverageThreshold(state: state, preferences: preferences)
        )
    }
}
