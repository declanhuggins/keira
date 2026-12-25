// SPDX-License-Identifier: MIT
import AppKit
import CoreImage
import IOSurface
import Metal
import os
import QuartzCore
import KeiraFilters
import SceneDrawing
import SceneInput

/// A desktop or shared-surface frame can be encoded while Metal finishes the previous draw.
/// Retain no drawables here. The completion handler only releases capacity.
final class DesktopFrameQueue: Sendable {
    private struct State {
        var outstanding = 0
        var failed = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let active = DispatchGroup()

    // Only the playback actor can submit. Completion on a Metal thread can
    // give back a slot even if the main run loop is busy evaluating a scene.
    func available() throws -> Bool {
        try state.withLock {
            guard !$0.failed else { throw ProviderError.frame }
            return $0.outstanding < 2
        }
    }

    func submit(_ buffer: MTLCommandBuffer) throws {
        try state.withLock {
            guard !$0.failed, $0.outstanding < 2 else { throw ProviderError.frame }
            $0.outstanding += 1
            active.enter()
        }
        buffer.addCompletedHandler { [self] completed in
            let failed = completed.status != .completed
            state.withLock {
                $0.outstanding -= 1
                if failed { $0.failed = true }
            }
            active.leave()
        }
        buffer.commit()
    }

    // No frame may overwrite a paused, replaced or synchronously read surface.
    func waitUntilIdle() { active.wait() }
}

@MainActor
final class Playback {
    private var frames: SceneFrames
    private var config: Launch { frames.config }
    private let channel: HostChannel
    private var budget: RenderBudget
    private var desktopFrames = DesktopFrameQueue()
    private var switchTask: Task<Void, Never>?
    private var spectrum: [Float] = []
    private var mediaExpiry: Task<Void, Never>?
    private var parentMonitor: DispatchSourceProcess?
    private static let encoders = DispatchSemaphore(value: 2)
    // Match the authored SDR framebuffer's encoded interpolation and alpha
    // blending. Mesh lighting and HDR tone mapping need linear radiance.
    private struct Contexts: Sendable {
        let queue: MTLCommandQueue
        private let linear: CIContext
        private let encoded: CIContext

        init(queue: MTLCommandQueue) {
            self.queue = queue
            linear = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates: false])
            encoded = CIContext(mtlCommandQueue: queue, options: [
                .cacheIntermediates: false, .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!
            ])
        }

        func context(for graph: SceneFrames) -> CIContext {
            graph.composition.requiresLinearColor ? linear : encoded
        }
    }

    private let contexts: Contexts
    private var gpu: CIContext { contexts.context(for: frames) }
    private var queue: MTLCommandQueue { contexts.queue }
    private let color = CGColorSpace(name: CGColorSpace.sRGB)!
    private let bounds: CGRect
    private let screenRect: CGRect
    private let layer: CAMetalLayer?
    private let window: NSWindow?
    private var surface: IOSurfaceRef?
    private var surfaceOutput: SurfacePresentation?
    private lazy var metalPresentation = MetalPresentation(device: queue.device)
    private var clock = SceneFrameClock()
    private var timer: Timer?
    private var displayLink: CADisplayLink?
    private var targetScreen: NSScreen?
    private var observers: [DispatchSourceSignal] = []
    private var pipe: DispatchSourceRead?
    private var commands = CommandFramer()
    private var pointer: CGPoint?
    private var previewPointer = PreviewPointer()
    private var paused = false
    private var needsFrame = false

    init(config: Launch, channel: HostChannel) throws {
        self.channel = channel
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw ProviderError.frame
        }
        frames = try SceneFrames(config: config, commandQueue: queue)
        budget = RenderBudget(config: config)
        contexts = Contexts(queue: queue)
        if let size = config.size {
            screenRect = .zero
            bounds = CGRect(origin: .zero, size: size)
            window = nil
            layer = nil
            surface = config.preview ? try Self.makeSurface(size) : nil
        } else {
            guard let screen = Self.display(config.display) else { throw ProviderError.display }
            targetScreen = screen
            let frame = config.spans ? NSScreen.screens.reduce(screen.frame) { $0.union($1.frame) } : screen.frame
            screenRect = frame
            let scale = screen.backingScaleFactor
            bounds = CGRect(x: 0, y: 0, width: round(frame.width * scale), height: round(frame.height * scale))
            guard bounds.width * bounds.height <= 33_554_432 else { throw ProviderError.display }
            surface = config.session != nil ? try Self.makeSurface(bounds.size) : nil
            if config.prepare || config.session != nil {
                window = nil
                layer = nil
            } else {
                let layer = CAMetalLayer()
                layer.device = device
                layer.pixelFormat = .bgra8Unorm
                layer.framebufferOnly = false
                layer.contentsScale = scale
                layer.drawableSize = bounds.size
                layer.colorspace = color
                window = Self.makeDesktopWindow(frame: frame, layer: layer)
                self.layer = layer
            }
        }
        if let surface { surfaceOutput = SurfacePresentation(device: device, surface: surface) }
    }

    static func makeDesktopWindow(frame: CGRect, layer: CAMetalLayer) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        // AppKit otherwise scales even a borderless window on first order-front.
        window.animationBehavior = .none
        window.setFrame(frame, display: false, animate: false)
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.layer = layer
        view.wantsLayer = true
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        window.backgroundColor = .black
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        window.isReleasedWhenClosed = false
        return window
    }

    private static func display(_ identifier: UUID?) -> NSScreen? {
        guard let identifier else { return NSScreen.screens.first }
        return NSScreen.screens.first { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let id = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
            else { return false }
            return CFUUIDCreateString(nil, id) as String == identifier.uuidString
        }
    }

    private static func makeSurface(_ size: CGSize) throws -> IOSurfaceRef {
        let attrs: [CFString: Any] = [
            kIOSurfaceWidth: Int(size.width), kIOSurfaceHeight: Int(size.height),
            kIOSurfaceBytesPerElement: 4, kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA,
            kIOSurfaceIsGlobal: true
        ]
        guard let value = IOSurfaceCreate(attrs as CFDictionary) else { throw ProviderError.frame }
        return value
    }

    private var canPlay: Bool { !config.prepare && config.size == nil }
    private var wantsSpectrum: Bool {
        canPlay && config.audioResponse && frames.composition.usesSpectrum
    }

    private var wantsMedia: Bool { canPlay && config.scripts && frames.composition.usesMedia }

    private func updateMedia(_ media: SceneMediaState?) {
        mediaExpiry?.cancel()
        mediaExpiry = nil
        frames.composition.setMediaState(media)
        if media != nil {
            // Dropped clear packets or a stalled reader must not leave a
            // private song title displayed indefinitely.
            mediaExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.updateMedia(nil)
            }
        }
        needsFrame = true
        if timer == nil && displayLink == nil { tick() }
    }

    private func syncSound() {
        guard canPlay else { return }
        frames.composition.soundtrack.setPlayback(paused: paused, muted: config.muted,
                                                   volume: config.volume, rate: config.rate)
    }

    func start() throws {
        let first = try image()
        let snapshot = try channel.poster.map { _ in try FrozenFrame(first, gpu: gpu, bounds: bounds) }
        if !config.asyncSnapshot, let url = channel.poster { try snapshot?.save(to: url) }
        try present(first)
        if let session = config.session, let surface { try session.publish(surfaceID: IOSurfaceGetID(surface)) }
        watchSignals()
        readCommands()
        window?.orderFrontRegardless()
        try ready()
        if config.asyncSnapshot, let url = channel.poster, let snapshot { Self.enqueue(snapshot, to: url) }
        syncSound()
        updateClock()
        if let duration = config.duration {
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in self?.finish() }
        }
    }

    private func ready(request: String? = nil) throws {
        let id = config.preview ? surface.map { IOSurfaceGetID($0) } : nil
        try channel.respond(surface: id, request: request, wantsSpectrum: wantsSpectrum, wantsMedia: wantsMedia)
    }

    private static func enqueue(_ frame: FrozenFrame, to url: URL) {
        let gate = encoders
        // Backpressure bounds the number of full-resolution images retained by
        // asynchronous PNG work even if commands arrive faster than the disk.
        guard gate.wait(timeout: .now()) == .success else {
            try? frame.save(to: url)
            return
        }
        DispatchQueue.global(qos: .utility).async {
            defer { gate.signal() }
            try? frame.save(to: url)
        }
    }

    // Still images stay resident without scheduling redraws. Property changes
    // can add or remove animated layers, so re-evaluate after every graph edit.
    private func updateClock() {
        let animate = (layer != nil || surface != nil) && !paused && !frames.composition.isStatic
        guard animate else {
            displayLink?.invalidate()
            displayLink = nil
            timer?.invalidate()
            timer = nil
            clock.suspend()
            desktopFrames.waitUntilIdle()
            return
        }
        clock.start(at: CACurrentMediaTime())
        guard timer == nil, displayLink == nil else { return }
        if let screen = targetScreen {
            let link = screen.displayLink(target: self, selector: #selector(refresh(_:)))
            let fps = Float(min(config.fps, max(1, screen.maximumFramesPerSecond)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(10, fps), maximum: fps, preferred: fps)
            displayLink = link
            link.add(to: .main, forMode: .common)
            return
        }
        // Offscreen exports have no corresponding NSScreen.

        let timer = Timer(timeInterval: 1 / Double(config.fps), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func refresh(_ link: CADisplayLink) {
        guard link === displayLink else { return }
        tick(presentationTime: link.targetTimestamp)
    }

    private func frame(consumingQueue: MTLCommandQueue?) throws -> SceneFrames.Frame {
        var down = false
        if config.interaction {
            let mouse = NSEvent.mouseLocation
            pointer = CGPoint(x: (mouse.x - screenRect.minX) / screenRect.width,
                              y: (screenRect.maxY - mouse.y) / screenRect.height)
            down = (NSEvent.pressedMouseButtons & 1) != 0
        } else if config.previewPointer, let sample = previewPointer.nextFrame() {
            pointer = sample.position
            down = sample.down
        }
        let frame = try frames.frame(at: clock.seconds, bounds: bounds, scale: budget.scale,
                                     pointer: pointer, spectrum: spectrum,
                                     pointerDown: down,
                                     consumingQueue: consumingQueue)
        let commands = frames.composition.consumeSoundCommands()
        if !commands.isEmpty { frames.composition.soundtrack.apply(commands) }
        if canPlay { frames.composition.applyScriptSounds() }
        return frame
    }

    private func image() throws -> CIImage {
        try frames.image(for: frame(consumingQueue: nil), bounds: bounds)
    }

    private func present(_ makeImage: @autoclosure () throws -> CIImage, on target: IOSurfaceRef? = nil) throws {
        desktopFrames.waitUntilIdle()
        if let surface = target ?? surface {
            gpu.render(try makeImage(), to: surface, bounds: bounds, colorSpace: color)
            return
        }
        guard let layer else { return }
        guard let drawable = layer.nextDrawable() else { throw ProviderError.frame }
        let image = try makeImage()
        guard let buffer = queue.makeCommandBuffer() else { throw ProviderError.frame }
        gpu.render(image, to: drawable.texture, commandBuffer: buffer, bounds: bounds, colorSpace: color)
        buffer.present(drawable)
        buffer.commit()
        buffer.waitUntilCompleted()
        guard buffer.status == .completed else { throw ProviderError.frame }
    }

    private func stream() throws {
        // Acquire the destination before requesting a temporary canvas. The
        // compositor can withdraw drawables during a display transition.
        let drawable = layer?.nextDrawable()
        guard let output = drawable?.texture ?? surfaceOutput?.texture else { return }
        let frame = try frame(consumingQueue: queue)
        guard let buffer = queue.makeCommandBuffer() else { throw ProviderError.frame }
        let input = frames.canPresentDirectly(frame, bounds: bounds)
            ? frames.composition.presentationTexture(for: frame.source) : nil
        let rendered = input.flatMap { metalPresentation?.encode(input: $0, output: output, buffer: buffer) }
        if rendered != true {
            let image = try frames.image(for: frame, bounds: bounds)
            if let surfaceOutput {
                surfaceOutput.encode(image, using: gpu, color: color, buffer: buffer)
            } else {
                gpu.render(image, to: output, commandBuffer: buffer, bounds: bounds, colorSpace: color)
            }
        }
        if let drawable { buffer.present(drawable) }
        try desktopFrames.submit(buffer)
    }

    private func tick(presentationTime: Double? = nil) {
        guard !paused || needsFrame else { return }
        do {
            // First frames, one-shot updates and adaptive quality measurements
            // require a completed GPU frame. Both clocks can stream active draws.
            let streaming = !paused && !budget.measuresGPU && !frames.composition.isStatic &&
                ((presentationTime != nil && layer != nil) || surfaceOutput != nil)
            if streaming, try !desktopFrames.available() { return }
            let now = CACurrentMediaTime()
            // Keep the last rendered timestamp on backpressure. The next
            // accepted tick advances through any missed display intervals.
            if !paused { clock.advance(to: presentationTime ?? now, rate: config.rate) }
            try autoreleasepool {
                if streaming { try stream() }
                else { try present(image()) }
            }
            budget.observe(CACurrentMediaTime() - now)
            needsFrame = false
        } catch { finish() }
    }

    private func watchSignals() {
        let parent = getppid()
        if parent > 1 {
            let monitor = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
            monitor.setEventHandler { [weak self] in self?.finish() }
            monitor.resume()
            parentMonitor = monitor
        }
        for number in [SIGUSR1, SIGUSR2, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                if number == SIGTERM { self.finish(); return }
                let paused = number == SIGUSR1
                guard self.paused != paused else { return }
                self.paused = paused
                self.syncSound()
                self.updateClock()
                if paused, self.mediaExpiry != nil { self.updateMedia(nil) }
            }
            source.resume()
            observers.append(source)
        }
    }

    private func readCommands() {
        let source = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var bytes = [UInt8](repeating: 0, count: 16384)
            let n = Darwin.read(STDIN_FILENO, &bytes, bytes.count)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { return }
            guard n > 0 else { self.finish(); return }
            var batch: [Data] = []
            self.commands.accept(Data(bytes.prefix(n))) { line in batch.append(line) }
            for line in batch { self.command(line) }
        }
        pipe = source
        source.resume()
    }

    private func command(_ data: Data) {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return }
        do {
            switch envelope.command {
            case "set-user-properties-v1":
                let props = try decoder.decode(PropertyUpdate.self, from: data).properties
                try PropertyUpdate.validate(props)
                let old = frames.composition.soundtrack
                try frames.composition.update(properties: props)
                frames.composition.soundtrack.adoptPlayback(from: old)
                syncSound()
                updateClock()
            case "preview-pointer-v1":
                guard config.previewPointer else { return }
                let point = try decoder.decode(PointerUpdate.self, from: data)
                guard previewPointer.accept(point) else { return }
            case "set-presentation-v1":
                let changes = try decoder.decode(LivePresentation.self, from: data)
                frames.configure(try changes.applying(to: config))
                syncSound()
            case "set-muted-v1":
                frames.mute(try decoder.decode(MuteUpdate.self, from: data).muted)
                syncSound()
                return
            case "set-spectrum-v1":
                guard wantsSpectrum, !paused, data.count < 512 else { return }
                guard let levels = try decoder.decode(SpectrumUpdate.self, from: data).levels else { return }
                spectrum = levels
                return
            case "set-media-v1":
                guard wantsMedia else { return }
                let media = try MediaUpdate.read(data)
                guard !paused || media == nil else { return }
                updateMedia(media)
                return
            case "load-project-v1":
                guard switchTask == nil else { throw ProviderError.configuration("switch already pending") }
                let change = try decoder.decode(ProjectChange.self, from: data)
                let (next, url) = try change.validate(current: config, channel: channel)
                load(next, request: change.requestToken, poster: url)
                return
            default: return
            }
            needsFrame = true
            if timer == nil && displayLink == nil { tick() }
        } catch {
            if envelope.command == "load-project-v1", let request = envelope.requestToken, UUID(uuidString: request) != nil {
                try? channel.respond(error: error, request: request)
            }
        }
    }

    private struct Prepared {
        let graph: SceneFrames
        let first: FrozenFrame
    }

    // Decoding, graph construction and first-frame work happen off the AppKit
    // actor. No object in the new graph is shared with the outgoing one.
    private nonisolated static func prepare(_ next: Launch, bounds: CGRect, pointer: CGPoint?,
                                            contexts: Contexts) async throws -> sending Prepared {
        // Drawing the first frame walks the same graph as the main thread.
        // The cooperative pool's small worker stacks can overflow in a Debug
        // renderer, even on one image. Only one switch can be in flight.
        try Task.checkCancellation()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let worker = Thread {
                    autoreleasepool {
                        do {
                            guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
                            let graph = try SceneFrames(config: next, commandQueue: contexts.queue)
                            guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
                            let image = try graph.image(at: 0, bounds: bounds, scale: next.resolution,
                                                        pointer: pointer, spectrum: [])
                            let first = try FrozenFrame(image, gpu: contexts.context(for: graph), bounds: bounds)
                            continuation.resume(returning: Prepared(graph: graph, first: first))
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
                worker.name = "Keira Scene preparation"
                worker.qualityOfService = .userInitiated
                worker.stackSize = 8 * 1024 * 1024
                worker.start()
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private func load(_ next: Launch, request: String, poster: URL?) {
        let bounds = bounds, contexts = contexts, point = pointer
        switchTask = Task { [weak self] in
            defer { self?.switchTask = nil }
            do {
                let prepared = try await Self.prepare(next, bounds: bounds, pointer: point, contexts: contexts)
                guard let self, !Task.isCancelled else { return }
                let first = CIImage(cgImage: prepared.first.image)
                if let poster, !next.asyncSnapshot { try prepared.first.save(to: poster) }
                if let session = next.session {
                    let isolated = try Self.makeSurface(bounds.size)
                    try present(first, on: isolated)
                    try session.publish(surfaceID: IOSurfaceGetID(isolated))
                    surface = isolated
                    surfaceOutput = SurfacePresentation(device: queue.device, surface: isolated)
                } else {
                    try present(first)
                }
                // This is the commit point. No failed warm-up can clear the
                // previous surface, audio, clock or animation state.
                frames.composition.soundtrack.setPlayback(paused: true, muted: true, volume: 0, rate: 1)
                frames = prepared.graph
                previewPointer = PreviewPointer()
                desktopFrames = DesktopFrameQueue()
                clock = SceneFrameClock()
                spectrum = []
                mediaExpiry?.cancel()
                mediaExpiry = nil
                budget = RenderBudget(config: next)
                syncSound()
                updateClock()
                try ready(request: request)
                if let poster, next.asyncSnapshot { Self.enqueue(prepared.first, to: poster) }
            } catch {
                guard !Task.isCancelled else { return }
                try? self?.channel.respond(error: error, request: request)
            }
        }
    }

    private func finish() {
        displayLink?.invalidate()
        timer?.invalidate()
        desktopFrames.waitUntilIdle()
        switchTask?.cancel()
        mediaExpiry?.cancel()
        parentMonitor?.cancel()
        frames.composition.soundtrack.setPlayback(paused: true, muted: true, volume: 0, rate: 1)
        pipe?.cancel()
        observers.forEach { $0.cancel() }
        window?.orderOut(nil)
        if config.size != nil {
            CFRunLoopStop(CFRunLoopGetMain())
        } else {
            NSApp.terminate(nil)
        }
    }
}

struct SceneFrameClock {
    private(set) var seconds = 0.0
    private var previous: Double?

    // Mute requests and live edits can reassert playback. Starting an
    // already ticking scene must preserve the last presentation interval.
    mutating func start(at time: Double) {
        if previous == nil { previous = time }
    }

    mutating func suspend() { previous = nil }

    mutating func advance(to sample: Double, rate: Double) {
        guard let previous, sample > previous else { return }
        seconds += Self.elapsed(previous: previous, sample: sample) * rate
        self.previous = sample
    }

    static func elapsed(previous: Double, sample: Double) -> Double {
        max(0, min(sample - previous, 0.25))
    }
}
