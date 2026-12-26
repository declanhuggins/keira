import Foundation

// Isolate policy evaluation from IORegistry, persisted preferences and the
// actual login session. The request decoder and playback policy are production.
enum PowerMonitor {
    struct PowerState {
        var thermalState: ProcessInfo.ThermalState = .nominal
        var isOnBattery = false
        var batteryLevel = 100
        var isGameModeActive = false
        var displayBrightness: Float = 1
        static let brightnessPauseThreshold: Float = 0.05
    }
}

@main struct WallpaperStartupTests {
    enum Mode { case locked, `default`, idle }
    enum Activity { case active, suspended(reason: String) }
    struct Request {
        var presentationMode: Mode?
        var activityState: Activity?
    }
    struct Box<Value> { var rawValue: Value }

    static func main() async throws {
        try await WallpaperCatalogTests.run()
        testColdLockScreenStartsWithoutNotification()
        testPreviewCannotSeedPlaybackState()
        testMissingFieldsPreserveState()
        testOnlyExplicitUnlockClearsLock()
        testSafetyPausesRemainEffective()
        testBoundedRequestDecoding()
        print("WallpaperStartupTests passed")
    }

    static func testColdLockScreenStartsWithoutNotification() {
        for activity in [Activity.active, .suspended(reason: "retained desktop")] {
            var state = WallpaperPlaybackContext()
            let request = WallpaperPresentationRequest(Box(rawValue: Request(
                presentationMode: .locked, activityState: activity
            )))
            state.apply(request, previousMode: "active", isPreview: false)
            precondition(state.isScreenLocked && state.mode == "locked")
            precondition(policy(state) == .full,
                         "A cold Lock Screen inherited stale desktop pause state")
        }
    }

    static func testPreviewCannotSeedPlaybackState() {
        var state = WallpaperPlaybackContext()
        state.isDisplayAsleep = true
        state.apply(WallpaperPresentationRequest(Request(
            presentationMode: .locked, activityState: .active
        )), previousMode: "active", isPreview: true)
        precondition(state.mode == "active" && state.activity == "active")
        precondition(!state.isScreenLocked && state.isDisplayAsleep)

        state.mode = "locked"
        state.isScreenLocked = true
        state.apply(WallpaperPresentationRequest(Request(
            presentationMode: .default, activityState: .active
        )), previousMode: "locked", isPreview: true)
        precondition(state.mode == "locked" && state.isScreenLocked && state.isDisplayAsleep)
    }

    static func testMissingFieldsPreserveState() {
        var state = WallpaperPlaybackContext()
        state.mode = "locked"
        state.activity = "suspended"
        state.isScreenLocked = true
        state.isDisplayAsleep = true
        for raw: Any? in [nil, Request(presentationMode: nil, activityState: nil)] {
            state.apply(WallpaperPresentationRequest(raw), previousMode: "locked", isPreview: false)
            precondition(state.mode == "locked" && state.activity == "suspended")
            precondition(state.isScreenLocked && state.isDisplayAsleep)
        }
        state.apply(WallpaperPresentationRequest(Request(
            presentationMode: nil, activityState: .active
        )), previousMode: "locked", isPreview: false)
        precondition(state.mode == "locked" && state.isScreenLocked)
        precondition(state.activity == "active" && !state.isDisplayAsleep)
        precondition(policy(state) == .full)
    }

    static func testOnlyExplicitUnlockClearsLock() {
        var state = WallpaperPlaybackContext()
        state.mode = "locked"
        state.isScreenLocked = true
        let desktop = WallpaperPresentationRequest(Request(
            presentationMode: .default, activityState: .active
        ))
        state.apply(desktop, previousMode: "default", isPreview: false)
        precondition(state.isScreenLocked,
                     "A separate desktop surface cleared the Lock Screen state")
        precondition(policy(state) == .full)
        state.apply(desktop, previousMode: "locked", isPreview: false)
        precondition(!state.isScreenLocked && state.mode == "default")
        precondition(policy(state) == .paused,
                     "Explicit unlock did not restore the desktop pause policy")
    }

    static func testSafetyPausesRemainEffective() {
        var state = WallpaperPlaybackContext()
        state.apply(WallpaperPresentationRequest(Request(
            presentationMode: .locked, activityState: .active
        )), previousMode: "active", isPreview: false)
        precondition(policy(state, userPaused: true) == .paused)
        precondition(policy(state, alwaysPauseLockScreen: true) == .paused)
        precondition(policy(state, thermal: .critical) == .paused)
        precondition(policy(state, battery: 9) == .paused)
        state.isDisplayAsleep = true
        precondition(policy(state) == .paused)
    }

    static func testBoundedRequestDecoding() {
        let request = Request(presentationMode: .locked, activityState: .suspended(reason: "display off"))
        let decoded = WallpaperPresentationRequest(Box(rawValue: Optional.some(Box(rawValue: request))))
        precondition(decoded.mode == "locked" && decoded.activity == "suspended")
        final class Cycle {
            var rawValue: Cycle?
            init() { rawValue = self }
        }
        let cycle = Cycle()
        defer { cycle.rawValue = nil }
        let missing = WallpaperPresentationRequest(cycle)
        precondition(missing.mode == nil && missing.activity == nil)
        struct Invalid { let presentationMode = 42; let activityState = 19 }
        let invalid = WallpaperPresentationRequest(Invalid())
        precondition(invalid.mode == nil && invalid.activity == nil)
    }

    static func policy(
        _ state: WallpaperPlaybackContext,
        userPaused: Bool = false,
        alwaysPauseLockScreen: Bool = false,
        thermal: ProcessInfo.ThermalState = .nominal,
        battery: Int = 100
    ) -> PlaybackPolicy {
        PlaybackPolicy.compute(
            presentationMode: state.mode, activityState: state.activity,
            isScreenLocked: state.isScreenLocked, isDisplayAsleep: state.isDisplayAsleep,
            userPaused: userPaused, alwaysPauseDesktop: true,
            alwaysPauseLockScreen: alwaysPauseLockScreen,
            pauseWhenOccluded: true, desktopOccluded: true,
            thermalState: thermal, isOnBattery: false, batteryLevel: battery,
            isGameModeActive: false
        )
    }
}
