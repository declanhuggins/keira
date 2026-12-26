import AppKit
import ExtensionFoundation
import Foundation

@main
final class KeiraWallpaperExtension: NSObject, AppExtension {
    override required init() {
        super.init()

        let frameworkPath = "/System/Library/PrivateFrameworks/WallpaperExtensionKit.framework/WallpaperExtensionKit"
        if let handle = dlopen(frameworkPath, RTLD_LAZY) {
            // Keep handle open — framework must stay loaded for vtable/C-function-pointer validity.
            _ = handle
            extensionLog("INIT (PID: \(ProcessInfo.processInfo.processIdentifier)) — WallpaperExtensionKit loaded")
            verifyRuntimeLayout()
            _ = VideoLibrary.shared.refreshActiveSelectionEntry()
            observeLibraryChanges()
            _ = WallpaperLifecycleObserver.shared
            WallpaperPrefs.shared.observeChanges()
            PowerMonitor.shared.startMonitoring()
            Task {
                for await _ in PowerMonitor.shared.stateChanges() {
                    Self.recomputeAndApplyPolicy()
                }
            }
        } else {
            let err = String(cString: dlerror())
            extensionLog("INIT (PID: \(ProcessInfo.processInfo.processIdentifier)) — dlopen failed: \(err)")
        }
    }

    /// Startup self-check: confirm the private WallpaperExtensionKit classes the
    /// extension bridges to are present after dlopen. This doesn't fail the
    /// launch — the per-call guards already fail closed — but it surfaces an
    /// unsupported OS/runtime layout in one clear log line up front instead of
    /// as scattered downstream failures, which is the documented manual
    /// compatibility check for OS upgrades.
    private func verifyRuntimeLayout() {
        let critical = [
            "WallpaperRemoteContextXPC",
            "WallpaperSnapshotXPC",
            "WallpaperCreationRequestXPC",
            "WallpaperSettingsViewModelsXPC",
            "WallpaperIDXPC",
        ]
        let missing = critical.filter { objc_getClass($0) == nil }
        var problems = missing.map { "missing \($0)" }

        if let snapshotClass = objc_getClass("WallpaperSnapshotXPC") as? AnyClass {
            let contract = WallpaperRuntimeCompatibility.snapshotContract(for: snapshotClass)
            problems.append(contentsOf: contract.problems.map { "WallpaperSnapshotXPC \($0)" })
            if contract.isUsable {
                extensionLog(
                    "  [SelfCheck] Snapshot XPC native secure-coding path OK "
                        + "(rawValue@\(contract.rawValueOffset ?? -1), size \(contract.instanceSize)); "
                        + "ISA swizzle intentionally disabled"
                )
            }
        }

        if problems.isEmpty {
            extensionLog("  [SelfCheck] Runtime layout OK — all \(critical.count) critical classes present")
        } else {
            extensionLog(
                "  [SelfCheck] UNSUPPORTED RUNTIME — \(problems.joined(separator: ", ")). "
                    + "Rendering/snapshots may be degraded."
            )
        }
    }

    /// Read current state at first-frame readiness as well as lifecycle changes.
    /// Startup may finish after the event that would otherwise apply this policy.
    static func currentPlaybackPolicy(forDisplayID displayID: UInt32? = nil) -> PlaybackPolicy {
        let context = WallpaperState.shared.playbackContext
        let prefs = WallpaperPrefs.shared
        return PlaybackPolicy.compute(
            presentationMode: context.mode,
            activityState: context.activity,
            isScreenLocked: context.isScreenLocked,
            isDisplayAsleep: context.isDisplayAsleep,
            userPaused: prefs.userPaused || displayID.map { prefs.pausedDisplays.contains($0) } == true,
            alwaysPauseDesktop: prefs.alwaysPauseDesktop,
            alwaysPauseLockScreen: prefs.alwaysPauseLockScreen,
            pauseWhenOccluded: prefs.pauseWhenOccluded,
            desktopOccluded: prefs.desktopOccluded,
            powerState: PowerMonitor.shared.currentState,
        )
    }

    /// Keep notification, preference, XPC, and startup paths on the same policy,
    /// including manual pauses for individual displays.
    static func recomputeAndApplyPolicy(animated: Bool = false) {
        for (_, context) in WallpaperState.shared.activeContexts() {
            context.remoteSceneRenderer?.holdFrame(currentPlaybackPolicy(forDisplayID: context.displayID) == .paused)
        }
        WallpaperState.shared.forEachRendererWithDisplay { renderer, displayID in
            renderer.applyPolicy(currentPlaybackPolicy(forDisplayID: displayID), animated: animated)
        }
    }

    /// A publication can change the media generation without changing the tile.
    private func observeLibraryChanges() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                _ = VideoLibrary.shared.refreshActiveSelectionEntry()
                traceLog("[Extension] Library changed")
            },
            "com.keiraengine.keira.wallpaper-extension.libraryChanged" as CFString,
            nil,
            .deliverImmediately,
        )
    }

    var configuration: some AppExtensionConfiguration {
        WallpaperExtensionConfig()
    }
}
