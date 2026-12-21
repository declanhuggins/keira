import AppKit
import ImageIO

/// Background preparation never shares a provider or a native session with live playback.
struct DesktopScenePreparation {
    struct Key: Equatable {
        let project: WallpaperProject
        let presentation: WallpaperPresentation
        let properties: [String: JSONValue]
        let quality: PlaybackQuality
        let options: SceneQualityOptions
        let resolution: RenderResolutionScale
        let display: ConnectedDisplayDescriptor
        let assetsPath: String
        let libraryRoots: [URL]
        let scriptsEnabled: Bool
    }

    private(set) var queue = [String]()
    private var stills = [(Key, CGImage)]()

    static func allowed(_ state: PlaybackPolicyState, thermal: ProcessInfo.ThermalState) -> Bool {
        state.isUserSessionActive && !state.isManuallyPaused && !state.isSystemSleeping
            && !state.isDisplaySleeping && !state.isScreenLocked && !state.isOnBatteryPower
            && !state.isLowPowerModeEnabled && !state.isAnotherApplicationFullscreen
            && thermal == .nominal
    }

    mutating func enqueue(_ id: String, priority: Bool) {
        if priority {
            queue.removeAll { $0 == id }
            queue.insert(id, at: 0)
            if queue.count > 4 { queue.removeLast() }
        } else if queue.count < 4 && !queue.contains(id) {
            queue.append(id)
        }
    }

    mutating func next() -> String? { queue.isEmpty ? nil : queue.removeFirst() }

    mutating func invalidate() {
        queue.removeAll()
        stills.removeAll()
    }

    mutating func remember(_ image: CGImage, for key: Key) {
        stills.removeAll { $0.0.project.id == key.project.id }
        stills.insert((key, image), at: 0)
        while stills.count > 4 { stills.removeLast() }
    }

    func image(for key: Key) -> CGImage? { stills.first { $0.0 == key }?.1 }

    static func thumbnail(_ data: Data) async -> CGImage? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }.value
    }

    @MainActor
    func showWhileLoading(_ key: Key) -> NSWindow? {
        guard let image = image(for: key), let screen = NSScreen.screens.first,
              screen.directDisplayID == key.display.runtimeDisplayID else { return nil }
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 2)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = NSImageView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.image = NSImage(cgImage: image, size: screen.frame.size)
        view.imageScaling = .scaleAxesIndependently
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        return window
    }
}
