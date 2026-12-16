import AppKit
import Combine
import ImageIO

enum ApplePictureMode: String, Codable, Sendable {
    case automatic, system, light, dark
}

extension WallpaperProject {
    var isDynamicPicture: Bool {
        sourceHint == .macOS && kind == .image && tags.contains("Dynamic")
    }

    var hasPictureSchedule: Bool {
        isDynamicPicture && (tags.contains("Solar") || tags.contains("Time of Day"))
    }
}

/// Apple stores the image indices in base64-encoded binary plists in HEIC XMP.
/// An ordinary image sequence without this metadata must stay on its primary image.
struct AppleDynamicPicture: Sendable {
    private struct Appearance: Decodable {
        let l: Int
        let d: Int
    }

    private struct Schedule: Decodable {
        struct Solar: Decodable {
            let i: Int
            let a: Double
            let z: Double
        }
        struct Time: Decodable {
            let i: Int
            let t: Double
        }
        let ap: Appearance?
        let si: [Solar]?
        let ti: [Time]?
    }

    private struct Frame: Sendable {
        let index: Int
        let fraction: Double
    }

    private let light: Int
    private let dark: Int
    private let frames: [Frame]
    let solar: Bool
    var timed: Bool { !frames.isEmpty }

    static func frame(at index: Int, in url: URL) -> CGImage? {
        guard url.isFileURL,
              let file = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              file.isRegularFile == true, file.isSymbolicLink != true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              (2...256).contains(CGImageSourceGetCount(source)),
              (0..<CGImageSourceGetCount(source)).contains(index) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, index, [
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    static func read(_ url: URL) -> Self? {
        guard url.isFileURL, ["heic", "heif"].contains(url.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              (2...256).contains(CGImageSourceGetCount(source)),
              let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return nil }
        for key in ["solar", "h24", "apr"] {
            guard let encoded = CGImageMetadataCopyStringValueWithPath(
                metadata, nil, "apple_desktop:\(key)" as CFString
            ) as String?, encoded.utf8.count <= 128 * 1024,
            let data = Data(base64Encoded: encoded),
            let picture = Self(key: key, data: data, count: CGImageSourceGetCount(source)) else { continue }
            return picture
        }
        return nil
    }

    init?(key: String, data: Data, count: Int) {
        guard (2...256).contains(count), data.count <= 96 * 1024 else { return nil }
        let decoder = PropertyListDecoder()
        let appearance: Appearance?
        var steps: [Frame] = []
        solar = key == "solar"
        if key == "apr" {
            appearance = try? decoder.decode(Appearance.self, from: data)
        } else {
            guard let schedule = try? decoder.decode(Schedule.self, from: data) else { return nil }
            appearance = schedule.ap
            if solar, let points = schedule.si, (2...512).contains(points.count) {
                for point in points {
                    guard (-90...90).contains(point.a), (0...360).contains(point.z) else { return nil }
                    // Project the authored solar direction onto a local 24-hour
                    // cycle without asking for location. East is 6am, west 6pm.
                    let altitude = point.a * .pi / 180
                    let azimuth = point.z * .pi / 180
                    let angle = atan2(-cos(altitude) * sin(azimuth), sin(altitude))
                    steps.append(Frame(index: point.i, fraction: 0.5 + angle / (2 * .pi)))
                }
            } else if key == "h24", let points = schedule.ti, (2...512).contains(points.count) {
                steps = points.map { Frame(index: $0.i, fraction: $0.t) }
            } else { return nil }
        }
        guard steps.allSatisfy({ (0..<count).contains($0.index) && (0...1).contains($0.fraction) }) else { return nil }
        frames = steps.sorted { $0.fraction < $1.fraction }
        // Some solar pictures (e.g. Solar Gradients) have no appearance pair.
        guard let day = appearance?.l ?? Self.nearest(to: 0.5, in: frames),
              let night = appearance?.d ?? Self.nearest(to: 0, in: frames),
              (0..<count).contains(day), (0..<count).contains(night) else { return nil }
        light = day
        dark = night
    }

    private static func nearest(to fraction: Double, in frames: [Frame]) -> Int? {
        func distance(_ frame: Frame) -> Double {
            let difference = abs(frame.fraction - fraction)
            return min(difference, 1 - difference)
        }
        return frames.min { distance($0) < distance($1) }?.index
    }

    func index(mode: ApplePictureMode, isDark: Bool, fraction: Double) -> Int {
        switch mode {
        case .light: return light
        case .dark: return dark
        case .automatic where timed:
            if solar { return Self.nearest(to: fraction, in: frames) ?? light }
            return frames.last { $0.fraction <= fraction }?.index ?? frames.last?.index ?? light
        case .automatic, .system: return isDark ? dark : light
        }
    }
}

@MainActor
final class ApplePictureMonitor {
    let url: URL
    private let picture: AppleDynamicPicture
    private(set) var index: Int
    var onChange: ((Int) -> Void)?
    var mode: ApplePictureMode {
        didSet { if oldValue != mode { refresh() } }
    }
    private var observations = Set<AnyCancellable>()

    init?(url: URL, mode: ApplePictureMode) {
        guard let picture = AppleDynamicPicture.read(url) else { return nil }
        self.url = url
        self.picture = picture
        self.mode = mode
        index = Self.currentIndex(picture, mode: mode)
        let notifications = [
            DistributedNotificationCenter.default().publisher(for: .init("AppleInterfaceThemeChangedNotification")),
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification),
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
            NotificationCenter.default.publisher(for: .NSSystemClockDidChange)
        ]
        Publishers.MergeMany(notifications).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &observations)
        // Also reconcile a missed appearance notification after sleep or login.
        Timer.publish(every: 60, tolerance: 5, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self, self.mode == .automatic || self.mode == .system else { return }
                self.refresh()
            }.store(in: &observations)
    }

    private static func currentIndex(_ picture: AppleDynamicPicture, mode: ApplePictureMode) -> Int {
        // Keira's own appearance override must not override the desktop.
        let dark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        let time = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return picture.index(mode: mode, isDark: dark,
                             fraction: Double((time.hour ?? 0) * 60 + (time.minute ?? 0)) / 1440)
    }

    private func refresh() {
        let next = Self.currentIndex(picture, mode: mode)
        guard next != index else { return }
        index = next
        onChange?(next)
    }
}
