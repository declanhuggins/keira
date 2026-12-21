import AppKit
import CoreGraphics
import Foundation
import IOKit.ps
import Observation

/// Main-actor bridge from macOS environment signals to the pure playback policy.
///
/// Fullscreen detection only reads WindowServer metadata from `CGWindowList`.
/// It does not inspect UI elements and therefore does not require Accessibility
/// permission. Window titles are deliberately not requested or used.
@MainActor
@Observable
final class PlaybackPolicyMonitor: NSObject {
    typealias DecisionHandler = @MainActor @Sendable (PlaybackPolicyDecision) -> Void
    typealias ApplicationSnapshotProvider = @MainActor () -> ApplicationPlaybackSnapshot
    typealias AudioActivityProvider = @MainActor () -> Bool
    typealias ContentDecisionHandler = @MainActor @Sendable (ApplicationRuleDecision?) -> Void

    private(set) var preferences: PlaybackPreferences
    private(set) var applicationRules: ApplicationRuleSet
    private(set) var state: PlaybackPolicyState
    private(set) var decision: PlaybackPolicyDecision
    private(set) var isRunning = false
    private struct Interruption: Equatable {
        let reason: PlaybackPolicyReason
        let ruleID: UUID?

        init?(_ decision: PlaybackPolicyDecision) {
            guard decision.canForcePlay else { return nil }
            reason = decision.reason
            ruleID = decision.applicationRuleDecision?.matchedRuleID
        }
    }
    @ObservationIgnored private var overriddenInterruption: Interruption?
    @ObservationIgnored private var observedSessionLock = false
    @ObservationIgnored private var thermalBudget = ThermalRenderBudget()

    @ObservationIgnored private let pollingInterval: TimeInterval
    @ObservationIgnored private let applicationSnapshotProvider: ApplicationSnapshotProvider
    @ObservationIgnored private let audioActivityProvider: AudioActivityProvider
    @ObservationIgnored private let decisionHandler: DecisionHandler?
    @ObservationIgnored var contentDecisionHandler: ContentDecisionHandler?
    @ObservationIgnored private var lastContentRuleDecision: ApplicationRuleDecision?
    @ObservationIgnored private var pollingTimer: Timer?
    @ObservationIgnored private var settledRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var distributedObserverTokens: [NSObjectProtocol] = []

    init(
        preferences: PlaybackPreferences = PlaybackPreferences(),
        applicationRules: ApplicationRuleSet = .empty,
        pollingInterval: TimeInterval = 0.75,
        applicationSnapshotProvider: @escaping ApplicationSnapshotProvider = {
            ApplicationPlaybackSnapshotProvider.capture()
        },
        audioActivityProvider: @escaping AudioActivityProvider = {
            ApplicationAudioActivityProvider.isAnotherApplicationPlayingAudio()
        },
        decisionHandler: DecisionHandler? = nil
    ) {
        precondition(pollingInterval > 0, "The playback-policy polling interval must be positive")

        let initialState = PlaybackPolicyState()
        self.preferences = preferences
        self.applicationRules = applicationRules
        self.state = initialState
        self.decision = PlaybackPolicyEvaluator.evaluate(
            state: initialState,
            preferences: preferences,
            applicationRules: applicationRules
        )
        self.pollingInterval = pollingInterval
        self.applicationSnapshotProvider = applicationSnapshotProvider
        self.audioActivityProvider = audioActivityProvider
        self.decisionHandler = decisionHandler
        super.init()
    }

    /// Starts workspace observation and low-frequency environment polling.
    func start() {
        guard !isRunning else { return }
        isRunning = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(thermalStateDidChange(_:)),
            name: ProcessInfo.thermalStateDidChangeNotification,
            object: nil
        )
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceWillSleep(_:)),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(powerStateDidChange(_:)),
            name: .NSProcessInfoPowerStateDidChange,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceScreensDidSleep(_:)),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceScreensDidWake(_:)),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceDidActivateApplication(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceApplicationSetDidChange(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceApplicationSetDidChange(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceApplicationVisibilityDidChange(_:)),
            name: NSWorkspace.didHideApplicationNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceApplicationVisibilityDidChange(_:)),
            name: NSWorkspace.didUnhideApplicationNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceSessionDidResignActive(_:)),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
        workspaceNotifications.addObserver(
            self,
            selector: #selector(workspaceSessionDidBecomeActive(_:)),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )

        let distributedCenter = DistributedNotificationCenter.default()
        distributedObserverTokens = [
            distributedCenter.addObserver(
                forName: .init("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setScreenLocked(true)
                }
            },
            distributedCenter.addObserver(
                forName: .init("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setScreenLocked(false)
                }
            },
        ]

        let decisionBeforeRefresh = decision
        sampleSession()
        refresh()
        if decision == decisionBeforeRefresh {
            decisionHandler?(decision)
        }

        let timer = Timer(timeInterval: pollingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sampleSession()
                self?.refresh()
            }
        }
        timer.tolerance = min(pollingInterval * 0.1, 0.25)
        pollingTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Stops observation. The most recent decision remains available to callers.
    func stop() {
        setForcePlay(false)
        guard isRunning else { return }

        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        let distributedCenter = DistributedNotificationCenter.default()
        distributedObserverTokens.forEach(distributedCenter.removeObserver)
        distributedObserverTokens.removeAll()
        settledRefreshTask?.cancel()
        settledRefreshTask = nil
        pollingTimer?.invalidate()
        pollingTimer = nil
        isRunning = false
    }

    func updatePreferences(_ preferences: PlaybackPreferences) {
        guard self.preferences != preferences else { return }
        let enablesAudioPolicy = self.preferences.audioPlayingBehavior == .keepRunning
            && preferences.audioPlayingBehavior != .keepRunning
        let powerObservationChanged = (self.preferences.lowBatteryRule == nil)
            != (preferences.lowBatteryRule == nil)
        self.preferences = preferences
        if enablesAudioPolicy && isRunning {
            refresh()
        } else {
            if preferences.audioPlayingBehavior == .keepRunning {
                state.isAnotherApplicationPlayingAudio = false
            }
            if powerObservationChanged && isRunning {
                updatePowerState()
            }
            reevaluate()
        }
    }

    func updateApplicationRules(_ applicationRules: ApplicationRuleSet) {
        guard self.applicationRules != applicationRules else { return }
        self.applicationRules = applicationRules
        reevaluate()
    }

    func setForcePlay(_ enabled: Bool) {
        guard enabled != decision.isForced else { return }
        overriddenInterruption = enabled ? Interruption(decision) : nil
        reevaluate()
    }

    func setManuallyPaused(_ isPaused: Bool) {
        guard state.isManuallyPaused != isPaused else { return }
        state.isManuallyPaused = isPaused
        reevaluate()
    }

    private func sampleSession() {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let active = session[kCGSessionOnConsoleKey] as? Bool else { return }
        reconcileSession(active: active, locked: session["CGSSessionScreenIsLocked"] as? Bool)
    }

    /// The lock key normally disappears on unlock. Only interpret absence as
    /// unlock after observing it set, so a late snapshot cannot undo a notification.
    func reconcileSession(active: Bool, locked: Bool?) {
        state.isUserSessionActive = active
        if let locked {
            state.isScreenLocked = locked
            observedSessionLock = locked
        } else if active && observedSessionLock {
            state.isScreenLocked = false
            observedSessionLock = false
        }
        if !active || state.isScreenLocked { clearDesktopApplicationState() }
    }

    /// Secure-screen presentation is intentionally independent from desktop
    /// occlusion. Driven by loginwindow notifications in production.
    func setScreenLocked(_ isLocked: Bool) {
        if !isLocked { observedSessionLock = false }
        guard state.isScreenLocked != isLocked else {
            if !isLocked { refreshAndScheduleSettledRefresh() }
            return
        }

        state.isScreenLocked = isLocked
        if isLocked {
            clearDesktopApplicationState()
            reevaluate()
        } else {
            refreshAndScheduleSettledRefresh()
        }
    }

    /// A switched-out user session owns no visible wallpaper surfaces, even
    /// when the secure lock screen for the current session allows animation.
    func setUserSessionActive(_ isActive: Bool) {
        guard state.isUserSessionActive != isActive else { return }
        state.isUserSessionActive = isActive
        if isActive {
            refreshAndScheduleSettledRefresh()
        } else {
            settledRefreshTask?.cancel()
            clearDesktopApplicationState()
            reevaluate()
        }
    }

    /// Refreshes the polled inputs immediately. Sleep state is notification-driven.
    func refresh() {
        guard !state.isSystemSleeping, !state.isDisplaySleeping, state.isUserSessionActive else {
            reevaluate()
            return
        }

        if state.isScreenLocked {
            clearDesktopApplicationState()
        } else {
            let applicationSnapshot = applicationSnapshotProvider()
            state.isAnotherApplicationVisible = applicationSnapshot.isAnyOtherApplicationVisible
            state.displayWindowCoverages = applicationSnapshot.displayCoverages
            state.isAnotherApplicationFullscreen = applicationSnapshot.isFrontmostApplicationFullscreen
            state.isAnotherApplicationPlayingAudio = preferences.audioPlayingBehavior != .keepRunning
                && audioActivityProvider()
            state.applicationRuleState = applicationSnapshot.ruleState
        }
        updatePowerState()
        reevaluate()
    }

    func refreshPowerState() {
        updatePowerState()
        reevaluate()
    }

    @objc private func workspaceWillSleep(_ notification: Notification) {
        state.isSystemSleeping = true
        reevaluate()
    }

    @objc private func workspaceDidWake(_ notification: Notification) {
        state.isSystemSleeping = false
        refresh()
    }

    @objc private func workspaceScreensDidSleep(_ notification: Notification) {
        state.isDisplaySleeping = true
        reevaluate()
    }

    @objc private func workspaceScreensDidWake(_ notification: Notification) {
        state.isDisplaySleeping = false
        refresh()
    }

    @objc private func workspaceDidActivateApplication(_ notification: Notification) {
        refreshAndScheduleSettledRefresh()
    }

    @objc private func workspaceApplicationSetDidChange(_ notification: Notification) {
        refreshAndScheduleSettledRefresh()
    }

    @objc private func workspaceApplicationVisibilityDidChange(_ notification: Notification) {
        refreshAndScheduleSettledRefresh()
    }

    @objc private func workspaceSessionDidResignActive(_ notification: Notification) {
        setUserSessionActive(false)
    }

    @objc private func workspaceSessionDidBecomeActive(_ notification: Notification) {
        setUserSessionActive(true)
    }

    @objc private nonisolated func thermalStateDidChange(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.isRunning else { return }
            self.refreshPowerState()
        }
    }

    @objc private func powerStateDidChange(_ notification: Notification) {
        refreshPowerState()
    }

    private func reevaluate() {
        let contentRuleDecision = ApplicationRuleEvaluator.evaluate(
            rules: applicationRules,
            state: state.applicationRuleState
        )
        if contentRuleDecision != lastContentRuleDecision {
            lastContentRuleDecision = contentRuleDecision
            contentDecisionHandler?(contentRuleDecision)
        }
        var nextDecision = PlaybackPolicyEvaluator.evaluate(
            state: state,
            preferences: preferences,
            applicationRules: applicationRules
        )
        if let interruption = overriddenInterruption {
            if !state.isDisplaySleeping, !state.isSystemSleeping, state.isUserSessionActive,
               Interruption(nextDecision) == interruption {
                nextDecision = PlaybackPolicyEvaluator.forcedPlayback(state: state, preferences: preferences)
            } else {
                overriddenInterruption = nil
            }
        }
        guard nextDecision != decision else { return }

        decision = nextDecision
        decisionHandler?(nextDecision)
    }

    /// WindowServer publishes activation and visibility changes asynchronously.
    /// Sample immediately for responsiveness, then twice after compositor state
    /// has settled so a newly opened/unhidden window cannot be missed for a full
    /// polling interval.
    private func refreshAndScheduleSettledRefresh() {
        refresh()
        settledRefreshTask?.cancel()
        settledRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            guard let self, self.isRunning else { return }
            self.refresh()
            do {
                try await Task.sleep(for: .milliseconds(330))
            } catch {
                return
            }
            guard self.isRunning else { return }
            self.refresh()
        }
    }

    private func clearDesktopApplicationState() {
        state.isAnotherApplicationVisible = false
        state.displayWindowCoverages = []
        state.isAnotherApplicationFullscreen = false
        state.isAnotherApplicationPlayingAudio = false
        state.applicationRuleState = ApplicationRuleState()
    }

    private func updatePowerState() {
        let level = thermalBudget.update(
            ProcessInfo.processInfo.thermalState, uptime: ProcessInfo.processInfo.systemUptime
        )
        if state.thermalLevel != level { state.thermalLevel = level }
        state.isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
        let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let source = snapshot.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() }
        state.isOnBatteryPower = source.map { ($0 as String) == kIOPSBatteryPowerValue } ?? false
        state.batteryChargePercent = nil
        if let snapshot, state.isOnBatteryPower, preferences.lowBatteryRule != nil {
            state.batteryChargePercent = Self.internalBatteryCharge(in: snapshot)
        }
    }

    private static func internalBatteryCharge(in snapshot: CFTypeRef) -> Double? {
        guard let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?
                    .takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  description[kIOPSIsPresentKey] as? Bool == true,
                  description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int,
                  maximum > 0,
                  (0...maximum).contains(current) else { continue }
            return Double(current) / Double(maximum) * 100
        }
        return nil
    }
}
