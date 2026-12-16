// Manual fixture: actual compressed-video renderer and remote host. Never bundled.
// Uses only a generated temporary movie; no user library, preferences or settings.
import AppKit
import AVFoundation
import QuartzCore

// Stub process services only. VideoRenderer and presentation code are production.
final class WallpaperState: Sendable {
    static let shared = WallpaperState()
    func markRendererUnready(_ renderer: VideoRenderer) { extensionLog("Renderer lost readiness") }
}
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
func traceLog(_ message: String) {}
func extensionLog(_ message: String) { print(message) }
private struct LayerReference: @unchecked Sendable { let value: CALayer }

@main struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let menu = NSMenu()
        let item = NSMenuItem()
        menu.addItem(item)
        let submenu = NSMenu()
        submenu.addItem(withTitle: "Quit Presentation Verification", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = submenu
        app.mainMenu = menu
        let delegate = Delegate()
        app.delegate = delegate
        app.run()
        _ = delegate
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var remote: CAContext?
    let content = CALayer()
    var host: CALayer?
    var presentation: WallpaperPresentation?
    var renderer: VideoRenderer?
    let status = NSTextField(labelWithString: "Preparing generated H.264 clip…")
    var refreshButton: NSButton!
    var pauseButton: NSButton!
    var timer: Timer?
    var setup: Task<Void, Never>?
    var observers: [NSObjectProtocol] = []
    var directory: URL?
    var refreshCount = 0
    var isPaused = false
    var lastEvent = "startup"
    var failure: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 590),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Keira Production Video Verification"
        window.minSize = NSSize(width: 620, height: 440)
        window.delegate = self
        let view = window.contentView!
        view.wantsLayer = true
        view.layer!.backgroundColor = NSColor.black.cgColor
        refreshButton = NSButton(title: "Refresh presentation 100 times", target: self, action: #selector(recover))
        pauseButton = NSButton(title: "Pause", target: self, action: #selector(togglePlayback))
        refreshButton.isEnabled = false
        pauseButton.isEnabled = false
        status.textColor = .labelColor
        status.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.addSubview(refreshButton)
        view.addSubview(pauseButton)
        view.addSubview(status)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        layoutSurface()
        guard let type = NSClassFromString("CALayerHost") as? CALayer.Type else { fail("CALayerHost unavailable"); return }
        let host = type.init()
        guard host.responds(to: NSSelectorFromString("setResizesHostedContext:")) else {
            fail("Hosted-context resizing is unavailable"); return
        }
        // Match WallpaperExtensionKit's WallpaperProxy host: destination points,
        // origin anchor and explicit hosted-context resizing.
        host.setValue(true, forKey: "resizesHostedContext")
        host.anchorPoint = .zero
        self.host = host
        layoutSurface()
        presentation = WallpaperPresentation(contentRoot: content)
        guard let remote = CAContext.remoteContext(withOptions: ["displayId": CGMainDisplayID()]) as? CAContext,
              remote.contextId != 0 else { fail("Cannot create remote context"); return }
        self.remote = remote
        remote.layer = presentation!.hostingRoot
        host.setValue(remote.contextId, forKey: "contextId")
        view.layer!.addSublayer(host)
        CATransaction.flush()
        observeSleepWake()
        let root = LayerReference(value: content)
        setup = Task { [weak self, root] in
            guard let self else { return }
            do {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("keira-video-probe-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                self.directory = directory
                let movie = directory.appendingPathComponent("generated-motion.mov")
                try await Self.makeMovie(at: movie)
                try Task.checkCancellation()
                let renderer = try await VideoRenderer.create(rootLayer: root.value, videoURL: movie, videoGravity: .resize)
                if Task.isCancelled { renderer.stop(); return }
                self.renderer = renderer
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    renderer.start { continuation.resume(with: $0.mapError { $0 as any Error }) }
                }
                try Task.checkCancellation()
                refreshButton.isEnabled = true
                pauseButton.isEnabled = true
                lastEvent = "first H.264 frame decoded"
                timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.updateStatus() }
                }
                updateStatus()
            } catch is CancellationError { } catch { fail(error.localizedDescription) }
        }
    }

    var viewportSize: CGSize {
        let size = window.contentView!.bounds.size
        return CGSize(width: max(size.width, 1), height: max(size.height - 90, 1))
    }
    func layoutSurface() {
        let size = viewportSize
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        WallpaperSurfaceGeometry.update(content, size: size, scale: window.backingScaleFactor)
        host?.bounds = CGRect(origin: .zero, size: size)
        host?.position = .zero
        refreshButton.frame = NSRect(x: 10, y: size.height + 45, width: 300, height: 32)
        pauseButton.frame = NSRect(x: 325, y: size.height + 45, width: 90, height: 32)
        status.frame = NSRect(x: 12, y: size.height + 8, width: max(size.width - 24, 1), height: 32)
        CATransaction.commit()
        CATransaction.flush()
        updateStatus()
    }
    func windowDidResize(_ notification: Notification) { lastEvent = "window resized"; layoutSurface() }
    func windowDidChangeBackingProperties(_ notification: Notification) { lastEvent = "backing scale changed"; layoutSurface() }
    func observeSleepWake() {
        let center = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.screensDidSleepNotification, true),
                                (NSWorkspace.didWakeNotification, false), (NSWorkspace.screensDidWakeNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.lastEvent = asleep ? "display/system sleep" : "display/system wake"
                    if !asleep { self.layoutSurface(); self.refreshPresentation(count: 1) }
                    self.renderer?.applyPolicy(asleep || self.isPaused ? .paused : .full)
                    self.updateStatus()
                }
            })
        }
    }
    @objc func recover() { lastEvent = "manual recovery"; refreshPresentation(count: 100); updateStatus() }
    func refreshPresentation(count: Int) {
        guard let presentation, let remote else { return }
        for _ in 0..<count {
            let size = viewportSize
            presentation.hostingRoot.transform = CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0)
            presentation.hostingRoot.bounds = content.bounds
            presentation.hostingRoot.position = CGPoint(x: size.width / 2, y: size.height / 2)
            WallpaperSurfaceGeometry.update(content, size: size, scale: window.backingScaleFactor)
            remote.layer = presentation.refresh()
            CATransaction.flush()
            refreshCount += 1
        }
    }
    @objc func togglePlayback() {
        isPaused.toggle()
        renderer?.applyPolicy(isPaused ? .paused : .full)
        pauseButton.title = isPaused ? "Resume" : "Pause"
        lastEvent = isPaused ? "manual pause" : "manual resume"
        updateStatus()
    }
    func updateStatus() {
        if let failure { status.stringValue = "Failed: \(failure)"; return }
        guard let renderer else { return }
        status.stringValue = String(format: "H.264 time %.2fs • rate %.1f • scale %.1fx • %d refreshes\n%@",
            CMTimebaseGetTime(renderer.timebase).seconds, CMTimebaseGetRate(renderer.timebase),
            window.backingScaleFactor, refreshCount, lastEvent)
    }
    func fail(_ message: String) { failure = message; extensionLog("Probe failed: \(message)"); updateStatus() }
    func applicationWillTerminate(_ notification: Notification) {
        setup?.cancel()
        timer?.invalidate()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        renderer?.stop()
        _ = remote?.perform(NSSelectorFromString("invalidate"))
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    nonisolated static func makeMovie(at url: URL) async throws {
        let width = 800, height = 500, frameCount = 180
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw probeError("Cannot encode fixture") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? probeError("Cannot start encoder") }
        writer.startSession(atSourceTime: .zero)
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        do {
            for frame in 0..<frameCount {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? probeError("Encoder stopped") }
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw probeError("Encoder timed out") }
                    try await Task.sleep(for: .milliseconds(10))
                }
                guard let pool = adaptor.pixelBufferPool else { throw probeError("Missing pixel buffer pool") }
                var pixel: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let pixel else {
                    throw probeError("Cannot allocate fixture frame")
                }
                CVPixelBufferLockBaseAddress(pixel, [])
                guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else {
                    CVPixelBufferUnlockBaseAddress(pixel, []); throw probeError("Cannot draw fixture frame")
                }
                for (index, rgb) in [[1.0, 0.1, 0.1], [0.1, 0.8, 0.1], [0.1, 0.2, 1.0], [1.0, 0.8, 0.0]].enumerated() {
                    context.setFillColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
                    context.fill(CGRect(x: (index % 2) * 400, y: (index / 2) * 250, width: 400, height: 250))
                }
                let phase = Double(frame) / Double(frameCount) * 2 * .pi
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                context.fillEllipse(in: CGRect(x: 360 + 310 * cos(phase), y: 210 + 170 * sin(phase), width: 80, height: 80))
                CVPixelBufferUnlockBaseAddress(pixel, [])
                guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)) else {
                    throw writer.error ?? probeError("Cannot append frame")
                }
            }
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? probeError("Movie did not finish") }
        } catch { writer.cancelWriting(); throw error }
    }
    nonisolated static func probeError(_ message: String) -> NSError {
        NSError(domain: "KEIRAPresentationProbe", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
