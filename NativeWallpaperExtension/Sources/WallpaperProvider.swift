// SPDX-License-Identifier: MIT
import AppKit
import Foundation
import IOKit.ps
import os
import QuartzCore

func extensionLog(_ text: String) {
    Logger(subsystem: "com.keiraengine.keira.wallpaper-extension", category: "provider").notice("\(text, privacy: .public)")
}

/// Extract value fields before leaving the XPC callback. Never retain a
/// framework request or use a URL supplied by a client to select media.
struct PresentationEvent: Sendable {
    let state: WallpaperPresentationRequest
    let destination: (size: CGSize, scale: CGFloat)?
    let display: UInt32?
    let preview: Bool?
    let choice: String?

    init(_ request: Any?) {
        state = WallpaperPresentationRequest(request)
        destination = WallpaperSurfaceGeometry.destination(in: request)
        choice = WallpaperChoiceRequest(request).entryID
        let mirror = request.map { Mirror(reflecting: $0) }
        let raw = mirror?.descendant("rawValue") ?? mirror?.descendant("box", "rawValue")
        display = raw.flatMap { Mirror(reflecting: $0).descendant("destination", "directDisplayID") as? UInt32 }
        preview = raw.flatMap { Mirror(reflecting: $0).descendant("isPreview") as? Bool }
    }
}

@MainActor
final class WallpaperProvider {
    static let shared = WallpaperProvider(store: .current, publish: NativeHostLivenessReceipt.publish)
    private let store: PublicationStore
    private let publish: (NativeHostLivenessSnapshot) -> Void
    private var revision: UInt64 = 0
    private(set) var surfaces: [UUID: HostedSurface] = [:]
    private var preferences = MotionPreferences()
    private let readPower: @MainActor () -> PowerReading
    private var power = PowerReading()
    private var locked = false
    private var asleep = false
    private var monitoring = false
    private var notifications = [Int32]()
    private var powerCheck: NSBackgroundActivityScheduler?
    private let clients = NSHashTable<WallpaperEndpoint>.weakObjects()

    init(store: PublicationStore, readPower: @escaping @MainActor () -> PowerReading = WallpaperProvider.systemPower,
         publish: @escaping (NativeHostLivenessSnapshot) -> Void) {
        self.store = store
        self.readPower = readPower
        self.publish = publish
        preferences = store.read(MotionPreferences.self, ["keira-prefs.json"]) ?? MotionPreferences()
    }

    func connect(_ endpoint: WallpaperEndpoint) {
        clients.add(endpoint)
        guard !monitoring else { return }
        monitoring = true
        _ = WallpaperLifecycleObserver.shared
        for change in ["prefsChanged", "selectionChanged", "libraryChanged"] {
            var token: Int32 = 0
            let name = "com.keiraengine.keira.wallpaper-extension." + change
            let status = notify_register_dispatch(name, &token, .main) { _ in
                MainActor.assumeIsolated {
                    if change == "prefsChanged" { Self.shared.preferencesChanged() }
                    else { Self.shared.reload(updateCatalog: change == "libraryChanged") }
                }
            }
            if status == NOTIFY_STATUS_OK { notifications.append(token) }
            else { extensionLog("Failed to observe \(change) (\(status))") }
        }
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.shared.refreshPower() }
        }
        let check = NSBackgroundActivityScheduler(identifier: "com.keiraengine.keira.wallpaper-extension.power")
        check.interval = 30
        check.repeats = true
        check.schedule { done in
            DispatchQueue.main.async { Self.shared.refreshPower() }
            done(.finished)
        }
        powerCheck = check
        refreshPower()
    }

    func acquire(_ id: UUID, event: PresentationEvent, reply: @escaping HostedSurface.Reply) {
        guard let geometry = event.destination, let preview = event.preview else {
            reply(nil, CocoaError(.coderInvalidValue) as NSError)
            return
        }
        let display = event.display ?? 0
        if let previous = surfaces[id], previous.display != display || previous.preview != preview {
            previous.close()
            surfaces[id] = nil
            report()
        }
        guard let surface = surfaces[id] ?? HostedSurface(id: id, display: display, preview: preview,
                                                         size: geometry.size, scale: geometry.scale, store: store)
        else { reply(nil, CocoaError(.featureUnsupported) as NSError); return }
        surfaces[id] = surface
        surface.report = { [weak self] in self?.report() }
        surface.retirement?.cancel()
        surface.retirement = nil
        surface.hosted = true
        surface.pendingReplies.append(reply)
        update(id, event: event, acquiring: true)
        extensionLog("[startup-presentation] \(id) mode=\(surface.playback.mode) activity=\(surface.playback.activity)")
        extensionLog("[startup-policy] \(id) \(preferences.policy(for: display, context: surface.playback, power: power))")
        if let selected = store.selected(fallback: event.choice) {
            surface.select(selected)
        } else if event.choice == nil, let legacy = store.legacyMovie {
            surface.select(PublishedWallpaper(id: "", filename: legacy.lastPathComponent))
        } else {
            invalidate(id)
        }
    }

    func update(_ id: UUID, event: PresentationEvent, acquiring: Bool = false) {
        guard let surface = surfaces[id], surface.hosted else { return }
        let oldMode = surface.playback.mode
        surface.playback.isScreenLocked = locked
        surface.playback.isDisplayAsleep = asleep
        surface.playback.apply(event.state, previousMode: oldMode, isPreview: surface.preview)
        if !surface.preview {
            locked = surface.playback.isScreenLocked
            asleep = surface.playback.isDisplayAsleep
        }
        surface.resize(event.destination)
        let activation = surface.presentation.recovery.transition(mode: event.state.mode, activity: event.state.activity)
        if activation || acquiring { surface.recover(acquiring ? "acquire" : "activation") }
        applyMotion()
        if !acquiring, activation, surface.installed == nil || surface.acknowledgement == nil,
           let current = store.selected() { surface.select(current) }
    }

    func invalidate(_ id: UUID) {
        guard let surface = surfaces[id], surface.hosted else { return }
        surface.release()
        report()
        surface.retirement = Task { [weak self, weak surface] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, let surface, surfaces[id] === surface, !surface.hosted else { return }
            surface.close()
            surfaces[id] = nil
        }
    }

    func reload(updateCatalog: Bool, fallback: String? = nil) {
        if let entry = store.selected(fallback: fallback) {
            for surface in surfaces.values where surface.hosted { surface.select(entry) }
        }
        let models = updateCatalog ? catalog() : nil
        for client in clients.allObjects { client.refresh(models) }
    }

    func catalog() -> AnyObject? {
        WallpaperKit.settings(SettingsCatalog(store: store, provider: "com.keiraengine.keira.wallpaper-extension"))
    }

    private func report() {
        revision &+= 1
        let active = surfaces.values.filter(\.hosted)
        let desktop = active.filter { !$0.preview }
        let media = active.compactMap(\.acknowledgement)
        publish(.init(revision: revision, activeContextCount: active.count, activeDesktopContextCount: desktop.count,
                      activeEntryIDs: Set(media.map(\.entryID)).sorted(),
                      activeNonPreviewEntryIDs: Set(media.filter { !$0.isPreview }.map(\.entryID)).sorted(),
                      hostedMedia: media, hostedScenes: active.compactMap(\.liveScene)))
    }

    func preferencesChanged() {
        guard let updated = store.read(MotionPreferences.self, ["keira-prefs.json"]) else { return }
        preferences = updated
        applyMotion(animated: true)
    }

    func lock(_ value: Bool) {
        locked = value
        for surface in surfaces.values where surface.hosted && !surface.preview {
            if value { surface.recover("screen-lock") }
            else if surface.playback.mode == "locked" { surface.playback.mode = "default" }
        }
        applyMotion(animated: !value)
    }

    func sleep(_ value: Bool) {
        asleep = value
        if !value { displaysChanged(reason: "wake"); refreshPower() }
        else { applyMotion() }
    }

    func displaysChanged(_ display: UInt32? = nil, reason: String) {
        for surface in surfaces.values where surface.hosted && !surface.preview
            && (display == nil || surface.display == display) {
            surface.resize(nil)
            surface.recover(reason)
        }
    }

    private func applyMotion(animated: Bool = false) {
        for surface in surfaces.values where surface.hosted {
            var context = surface.playback
            context.isDisplayAsleep = asleep
            context.isScreenLocked = locked && !surface.preview
            let next = preferences.policy(for: surface.display, context: context, power: power)
            surface.apply(next, animated: animated && !asleep && !locked)
        }
    }

    private func refreshPower() {
        power = readPower()
        applyMotion()
    }

    private static func systemPower() -> PowerReading {
        var reading = PowerReading(thermalState: ProcessInfo.processInfo.thermalState)
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let fields = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                      fields[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                reading.isOnBattery = fields[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
                reading.batteryLevel = fields[kIOPSCurrentCapacityKey] as? Int ?? 100
            }
        }
        let panel = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleBacklightDisplay"))
        if panel != 0 {
            defer { IOObjectRelease(panel) }
            let values = IORegistryEntryCreateCFProperty(panel, "IODisplayParameters" as CFString, nil, 0)?.takeRetainedValue()
            if let table = values as? [String: Any], let range = table["brightness"] as? [String: NSNumber],
               let current = range["value"], let hi = range["max"], let lo = range["min"], hi.floatValue > lo.floatValue {
                reading.displayBrightness = (current.floatValue - lo.floatValue) / (hi.floatValue - lo.floatValue)
            }
        }
        return reading
    }
}
