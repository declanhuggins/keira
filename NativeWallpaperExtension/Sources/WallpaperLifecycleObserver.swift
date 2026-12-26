import AppKit

/// Register once per extension process, retain observer tokens, and unregister
/// with the owner. XPC presentation updates remain authoritative when AppKit
/// wake notifications are not delivered to the background extension.
final class WallpaperLifecycleObserver: @unchecked Sendable {
    static let shared = WallpaperLifecycleObserver()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var displayCallbackRegistered = false

    private init() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            observe(name, on: workspace) { _ in
                WallpaperState.shared.isDisplayAsleep = true
                KeiraWallpaperExtension.recomputeAndApplyPolicy()
                extensionLog("[Extension] Display/system sleep")
            }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            observe(name, on: workspace) { _ in
                WallpaperState.shared.isDisplayAsleep = false
                Lifecycle.queue.async {
                    WallpaperState.shared.displayConfigurationChanged(reason: "wake")
                }
                KeiraWallpaperExtension.recomputeAndApplyPolicy()
                extensionLog("[Extension] Display/system wake")
            }
        }
        let result = CGDisplayRegisterReconfigurationCallback(Self.displayChanged, nil)
        displayCallbackRegistered = result == .success
        if !displayCallbackRegistered {
            extensionLog("[Extension] Display recovery callback unavailable (CGError \(result.rawValue)); XPC recovery remains enabled")
        }
        let distributed = DistributedNotificationCenter.default()
        observe(.init("com.apple.screenIsLocked"), on: distributed) { _ in
            WallpaperState.shared.isScreenLocked = true
            Lifecycle.queue.async {
                for (key, context) in WallpaperState.shared.activeContexts() where !context.isPreview {
                    WallpaperState.shared.requestPresentationRecovery(for: key, reason: "screen-lock")
                }
            }
            KeiraWallpaperExtension.recomputeAndApplyPolicy()
            extensionLog("[Extension] Screen locked")
        }
        observe(.init("com.apple.screenIsUnlocked"), on: distributed) { _ in
            WallpaperState.shared.isScreenLocked = false
            KeiraWallpaperExtension.recomputeAndApplyPolicy()
            extensionLog("[Extension] Screen unlocked — recomputed policy")
        }
    }

    private func observe(
        _ name: Notification.Name, on center: NotificationCenter,
        using block: @escaping @Sendable (Notification) -> Void
    ) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: block)))
    }

    private static let displayChanged: CGDisplayReconfigurationCallBack = { display, flags, _ in
        guard !flags.contains(.beginConfigurationFlag), !flags.isEmpty else { return }
        Lifecycle.queue.async {
            WallpaperState.shared.displayConfigurationChanged(displayID: display, reason: "display-reconfigured")
        }
    }

    deinit {
        for (center, token) in observers { center.removeObserver(token) }
        if displayCallbackRegistered { CGDisplayRemoveReconfigurationCallback(Self.displayChanged, nil) }
    }
}
