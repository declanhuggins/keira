import AppKit
import Observation

/// Solar position uses UTC, east-positive longitude and NOAA's 90.833° sunrise threshold.
/// https://gml.noaa.gov/grad/solcalc/solareqns.PDF
enum SolarClock {
    static func isDay(_ date: Date, latitude: Double, longitude: Double) -> Bool? {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.gmt
        guard let day = calendar.ordinality(of: .day, in: .year, for: date),
              let days = calendar.range(of: .day, in: .year, for: date)?.count else { return nil }
        let minutes = date.timeIntervalSince(calendar.startOfDay(for: date)) / 60
        let angle = 2 * Double.pi / Double(days) * (Double(day - 1) + minutes / 1440 - 0.5)
        let correction = 229.18 * (0.000075 + 0.001868 * cos(angle) - 0.032077 * sin(angle)
            - 0.014615 * cos(2 * angle) - 0.040849 * sin(2 * angle))
        let declination = 0.006918 - 0.399912 * cos(angle) + 0.070257 * sin(angle)
            - 0.006758 * cos(2 * angle) + 0.000907 * sin(2 * angle)
            - 0.002697 * cos(3 * angle) + 0.00148 * sin(3 * angle)
        let hour = ((minutes + correction + 4 * longitude) / 4 - 180) * .pi / 180
        let lat = latitude * .pi / 180
        let altitude = sin(lat) * sin(declination) + cos(lat) * cos(declination) * cos(hour)
        return altitude >= cos(90.833 * .pi / 180)
    }
}

enum WallpaperTrigger: String, CaseIterable, Codable, Identifiable {
    case sunrise, sunset, light, dark
    var id: Self { self }
    var title: String {
        switch self {
        case .sunrise: "Sunrise"
        case .sunset: "Sunset"
        case .light: "Light Appearance"
        case .dark: "Dark Appearance"
        }
    }
}

struct WallpaperAutomationRules: Codable, Equatable {
    var selections: [WallpaperTrigger: String] = [:]
    var latitude: Double?
    var longitude: Double?
    var locationName: String?

    func solarTrigger(at date: Date) -> WallpaperTrigger? {
        guard let latitude, let longitude,
              let day = SolarClock.isDay(date, latitude: latitude, longitude: longitude) else { return nil }
        return day ? .sunrise : .sunset
    }
}

@MainActor
@Observable
final class WallpaperAutomation: NSObject {
    static let shared = WallpaperAutomation()
    private static let key = "keira.automation.v1"
    private(set) var rules = WallpaperAutomationRules()
    private(set) var spaceCount = 0
    @ObservationIgnored weak var store: WallpaperStore?
    @ObservationIgnored private var markers: [(NSWindow, String)] = []
    @ObservationIgnored private var previousSpaceProject: String?
    @ObservationIgnored private var previousFocusProject: String?
    @ObservationIgnored private var activeFocusID: String?
    private(set) var activeSpaceID: String?
    @ObservationIgnored private var lastSolar: WallpaperTrigger?
    @ObservationIgnored private var lastStyle: WallpaperTrigger?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var spaceTask: Task<Void, Never>?

    func start(_ store: WallpaperStore) {
        guard self.store == nil else { return }
        self.store = store
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(WallpaperAutomationRules.self, from: data) { rules = saved }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        restartClock()
    }

    func set(_ trigger: WallpaperTrigger, to id: String?) {
        rules.selections[trigger] = id
        save()
    }

    func setCoordinates(latitude: Double?, longitude: Double?, name: String? = nil) {
        rules.latitude = latitude
        rules.longitude = longitude
        rules.locationName = name
        save()
    }

    private func save() {
        if let encoded = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(encoded, forKey: Self.key) }
        restartClock()
    }

    private func restartClock() {
        timer?.invalidate()
        timer = nil
        guard !rules.selections.isEmpty else { return }
        lastStyle = nil
        lastSolar = nil
        tick()
        let next = Date(timeIntervalSince1970: ceil(Date().timeIntervalSince1970 / 60) * 60)
        let timer = Timer(fire: next, interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func wake() { tick() }

    private func tick() {
        guard !rules.selections.isEmpty, let store, !store.projects.isEmpty, !store.isRefreshing else { return }
        let style: WallpaperTrigger = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        let solar = rules.solarTrigger(at: Date())
        let styleChanged = style != lastStyle
        let solarChanged = solar != lastSolar
        lastStyle = style
        lastSolar = solar
        guard activeSpaceID == nil, activeFocusID == nil else { return }
        if solarChanged, let solar, let id = rules.selections[solar] { apply(id) }
        else if styleChanged, let id = rules.selections[style] { apply(id) }
    }

    private func apply(_ id: String?) {
        guard let id, let store, store.appliedProjectID != id,
              let project = store.project(withID: id), store.allowsAutomation(project) else { return }
        store.applyManually(project: project, remember: false)
    }

    func focus(_ id: String?) {
        if let id {
            if activeFocusID == nil { previousFocusProject = store?.appliedProjectID }
            activeFocusID = id
            apply(id)
        } else if let current = activeFocusID {
            activeFocusID = nil
            if store?.appliedProjectID == current { apply(activeSpaceID ?? previousFocusProject) }
            previousFocusProject = nil
        }
    }

    // AppKit does not expose persistent Space IDs. Transparent, noninteractive
    // per-Space windows let us follow switches during this login without private APIs.
    func assignCurrentSpace(_ project: WallpaperProject) {
        guard let store, store.allowsAutomation(project) else { return }
        removeCurrentMarkers()
        let marker = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                              styleMask: .borderless, backing: .buffered, defer: false)
        marker.backgroundColor = .clear
        marker.isOpaque = false
        marker.hasShadow = false
        marker.ignoresMouseEvents = true
        marker.isExcludedFromWindowsMenu = true
        marker.isReleasedWhenClosed = false
        marker.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenNone]
        marker.orderBack(nil)
        markers.append((marker, project.id))
        spaceCount = markers.count
        reconcileSpace()
    }

    func clearCurrentSpace() {
        removeCurrentMarkers()
        spaceCount = markers.count
        reconcileSpace()
    }

    private func removeCurrentMarkers() {
        markers.removeAll { marker, _ in
            guard marker.isOnActiveSpace else { return false }
            marker.orderOut(nil)
            return true
        }
    }

    @objc private func spaceChanged() {
        guard !markers.isEmpty else { return }
        spaceTask?.cancel()
        spaceTask = Task {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            reconcileSpace()
        }
    }

    private func reconcileSpace() {
        let id = markers.last(where: { $0.0.isOnActiveSpace })?.1
        guard id != activeSpaceID else { return }
        let previous = activeSpaceID
        if previous == nil { previousSpaceProject = activeFocusID == nil ? store?.appliedProjectID : previousFocusProject }
        activeSpaceID = id
        if activeFocusID == nil, id != nil || store?.appliedProjectID == previous {
            apply(id ?? previousSpaceProject)
        }
        if id == nil { previousSpaceProject = nil }
    }
}

extension WallpaperStore {
    func allowsAutomation(_ project: WallpaperProject) -> Bool {
        !isHidden(project) && isContentVisible(project) && project.canApply &&
            (project.kind != .scene || settings.enablesExperimentalSceneRuntime)
    }
}
