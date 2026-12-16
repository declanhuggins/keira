import ColorSync
import CoreGraphics
import Darwin
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
@preconcurrency import IOSurface
import Metal
import os
import QuartzCore

struct RemoteSceneSession: Decodable, Sendable {
    let schemaVersion: Int
    let contextID: UInt32
    let providerPID: Int32
    let sessionToken: String
    /// An IOSurface-backed provider drawable. The extension hosts this inside
    /// its own CAContext so Scene animation remains visible on the secure Lock
    /// Screen, which rejects contexts/layer hosts owned by another process.
    let surfaceID: UInt32?

    /// Identity of one published provider surface. A Scene provider relaunch can
    /// reuse the entry while changing this tuple; presentation updates must never
    /// keep the renderer that points at the previous process/surface.
    func matchesPublishedSurface(_ other: RemoteSceneSession) -> Bool {
        sessionToken == other.sessionToken
            && providerPID == other.providerPID
            && surfaceID == other.surfaceID
            && contextID == other.contextID
    }
}

enum RemoteSceneBridge {
    private struct Request: Decodable {
        let schemaVersion: Int
        let sessionToken: String
    }

    static func session(for choice: String?, displayID: UInt32? = nil) -> RemoteSceneSession? {
        guard let choice, PathSafety.isValidEntryID(choice) else { return nil }
        let entryDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/videos", isDirectory: true)
            .appendingPathComponent(choice, isDirectory: true)
        guard entryDirectory.resolvingSymlinksInPath().path == entryDirectory.standardizedFileURL.path else {
            return nil
        }
        if let displayID, let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
           let session = loadSession(in: entryDirectory, suffix: "-" + (CFUUIDCreateString(nil, uuid) as String)) {
            return session
        }
        return loadSession(in: entryDirectory, suffix: "")
    }

    private static func loadSession(in entryDirectory: URL, suffix: String) -> RemoteSceneSession? {
        let requestURL = entryDirectory.appendingPathComponent("scene-request\(suffix).json")
        let sessionURL = entryDirectory.appendingPathComponent("scene-session\(suffix).json")

        guard let requestData = safeData(at: requestURL),
              let sessionData = safeData(at: sessionURL),
              let request = try? JSONDecoder().decode(Request.self, from: requestData),
              let session = try? JSONDecoder().decode(RemoteSceneSession.self, from: sessionData),
              request.schemaVersion == 1,
              session.schemaVersion == 1,
              request.sessionToken == session.sessionToken,
              session.sessionToken.utf8.count >= 32,
              session.contextID != 0,
              session.providerPID > 1,
              processExists(session.providerPID)
        else { return nil }
        return session
    }

    /// A sandboxed wallpaper extension can be denied permission to signal the
    /// Scene provider even though both processes belong to the logged-in user.
    /// For `kill(pid, 0)`, `EPERM` still proves that the PID exists; only `ESRCH`
    /// means the provider has gone away. Treating every nonzero result as dead
    /// made valid live Scene sessions fall through to their square preview.
    private static func processExists(_ pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    static func image(for entry: VideoEntry) -> CGImage? {
        guard entry.kind == "image" || entry.kind == "scene" else { return nil }
        if let fallback = VideoLibrary.shared.fullQualityFallbackImage(for: entry) {
            return fallback
        }
        guard let url = VideoLibrary.shared.catalogMediaURL(for: entry),
              let source = CGImageSourceCreateWithURL(url as CFURL, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    static func surface(for session: RemoteSceneSession) -> IOSurface? {
        guard let surfaceID = session.surfaceID, surfaceID != 0 else { return nil }
        return IOSurfaceLookup(surfaceID)
    }

    static func installSurface(
        _ surface: IOSurface,
        in rootLayer: CALayer,
        scaling: String?,
        displayID: UInt32?,
        presentation: VideoEntry
    ) -> RemoteSceneRenderer? {
        RemoteSceneRenderer(
            surface: surface,
            rootLayer: rootLayer,
            scaling: scaling,
            displayID: displayID,
            presentation: presentation
        )
    }

    static func installImage(
        _ image: CGImage,
        in rootLayer: CALayer,
        presentation: VideoEntry
    ) -> Bool {
        guard let sample = makeStillSampleBuffer(from: image) else { return false }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            for index in 0 ..< CFArrayGetCount(attachments) {
                let dictionary = unsafeBitCast(
                    CFArrayGetValueAtIndex(attachments, index),
                    to: CFMutableDictionary.self
                )
                CFDictionarySetValue(
                    dictionary,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = videoGravity(for: presentation.scaling)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        WallpaperSurfaceGeometry.fit(layer, to: rootLayer)
        rootLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        rootLayer.addSublayer(layer)
        layer.sampleBufferRenderer.enqueue(sample)
        RemoteSceneRenderer.updateMediaFraming(presentation, in: rootLayer)
        WallpaperSurfaceGeometry.layoutContent(rootLayer)
        CATransaction.commit()
        CATransaction.flush()
        return true
    }

    static func videoGravity(for scaling: String?) -> AVLayerVideoGravity {
        switch scaling {
        case "free", "fit", "center": .resizeAspect
        case "stretch": .resize
        default: .resizeAspectFill
        }
    }

    private static func safeData(at url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
        ]), values.isRegularFile == true, values.isSymbolicLink != true,
              (values.fileSize ?? Int.max) <= 16 * 1_024
        else { return nil }
        return try? Data(contentsOf: url, options: [.mappedIfSafe])
    }
}

/// Continuously presents the provider's shared IOSurface through a CAMetalLayer
/// owned by the wallpaper extension. Assigning an IOSurface to CALayer.contents
/// only damages the layer once; later producer writes become visible chiefly
/// when unrelated window movement causes WindowServer to repaint the desktop.
/// A real Metal present on every display tick gives Core Animation an explicit
/// frame boundary and prevents the patchy/jumpy updates that static hosting
/// produces.
final class RemoteSceneRenderer: @unchecked Sendable {
    private let rootLayer: CALayer
    private let metalLayer: WallpaperSceneLayer
    private let tintLayer = CALayer()
    private var outgoingLayers: [CALayer] = []
    private let commandQueue: any MTLCommandQueue
    private let sourceTexture: any MTLTexture
    private let renderQueue = DispatchQueue(
        label: "com.keiraengine.keira.wallpaper-extension.remote-scene",
        qos: .userInteractive
    )
    private let renderInFlight = OSAllocatedUnfairLock(initialState: false)
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private var displayLink: CVDisplayLink?
    private let holdingFrame = OSAllocatedUnfairLock(initialState: false)
    private let firstBlitCompleted = OSAllocatedUnfairLock(initialState: false)
    var hasCompletedFrame: Bool { firstBlitCompleted.withLock { $0 } }

    /// Preserve the last presented drawable across sleep. A new context still
    /// gets its initial copy, even when the desktop policy is already paused.
    func holdFrame(_ hold: Bool) {
        let wasHolding = holdingFrame.withLock { value in
            let old = value
            value = hold
            return old
        }
        if wasHolding && !hold { requestFrame() }
    }

    init?(
        surface: IOSurface,
        rootLayer: CALayer,
        scaling: String?,
        displayID: UInt32?,
        presentation: VideoEntry?
    ) {
        guard surface.width > 0, surface.height > 0,
              let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            return nil
        }

        let sourceDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: surface.width,
            height: surface.height,
            mipmapped: false
        )
        sourceDescriptor.storageMode = .shared
        sourceDescriptor.usage = .shaderRead
        guard let sourceTexture = device.makeTexture(
            descriptor: sourceDescriptor,
            iosurface: surface,
            plane: 0
        ) else {
            return nil
        }

        self.rootLayer = rootLayer
        self.commandQueue = commandQueue
        self.sourceTexture = sourceTexture

        let metalLayer = WallpaperSceneLayer()
        self.metalLayer = metalLayer
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.displaySyncEnabled = true
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.drawableSize = CGSize(width: surface.width, height: surface.height)
        Self.applyPresentation(
            presentation,
            to: metalLayer,
            tintLayer: tintLayer,
            in: rootLayer,
            scaling: scaling
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Keep the outgoing poster or last drawable visible until the GPU
        // has actually completed the first copy from the new IOSurface.
        outgoingLayers = rootLayer.sublayers ?? []
        metalLayer.opacity = 0
        tintLayer.opacity = 0
        rootLayer.masksToBounds = true
        rootLayer.addSublayer(metalLayer)
        if (presentation?.tintStrength ?? 0) > 0.001 {
            rootLayer.addSublayer(tintLayer)
        }
        CATransaction.commit()
        CATransaction.flush()

        var link: CVDisplayLink?
        let createResult: CVReturn
        if let displayID, displayID != 0 {
            createResult = CVDisplayLinkCreateWithCGDisplay(displayID, &link)
        } else {
            createResult = CVDisplayLinkCreateWithActiveCGDisplays(&link)
        }
        guard createResult == kCVReturnSuccess, let link else {
            metalLayer.removeFromSuperlayer()
            tintLayer.removeFromSuperlayer()
            return nil
        }
        displayLink = link
        CVDisplayLinkSetOutputHandler(link) { [weak self] _, _, _, _, _ in
            self?.requestFrame()
            return kCVReturnSuccess
        }
        guard CVDisplayLinkStart(link) == kCVReturnSuccess else {
            displayLink = nil
            metalLayer.removeFromSuperlayer()
            tintLayer.removeFromSuperlayer()
            return nil
        }
        requestFrame()
    }

    func stop(retainingLastFrame: Bool = false) {
        let shouldStop = stopped.withLock { value -> Bool in
            guard !value else { return false }
            value = true
            return true
        }
        guard shouldStop else { return }
        if let displayLink {
            CVDisplayLinkStop(displayLink)
            self.displayLink = nil
        }
        renderQueue.sync {}
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !retainingLastFrame || !hasCompletedFrame {
            metalLayer.removeFromSuperlayer()
            tintLayer.removeFromSuperlayer()
        }
        outgoingLayers.removeAll()
        CATransaction.commit()
    }

    /// Changes framing and tint on the existing Metal presenter. The display
    /// link, IOSurface, CAContext, and provider process all remain untouched.
    func updatePresentation(_ presentation: VideoEntry, scaling: String?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Self.applyPresentation(
            presentation,
            to: metalLayer,
            tintLayer: tintLayer,
            in: rootLayer,
            scaling: scaling
        )
        if (presentation.tintStrength ?? 0) > 0.001 {
            if tintLayer.superlayer !== rootLayer {
                rootLayer.addSublayer(tintLayer)
            }
        } else {
            tintLayer.removeFromSuperlayer()
        }
        CATransaction.commit()
        CATransaction.flush()
    }

    private func requestFrame() {
        guard !stopped.withLock({ $0 }),
              !holdingFrame.withLock({ $0 }) || !hasCompletedFrame else { return }
        let shouldRender = renderInFlight.withLock { value -> Bool in
            guard !value else { return false }
            value = true
            return true
        }
        guard shouldRender else { return }
        renderQueue.async { [weak self] in
            guard let self else { return }
            defer { self.renderInFlight.withLock { $0 = false } }
            self.drawFrame()
        }
    }

    private func drawFrame() {
        guard !stopped.withLock({ $0 }) else { return }
        autoreleasepool {
            guard let drawable = metalLayer.nextDrawable(),
                  drawable.texture.width == sourceTexture.width,
                  drawable.texture.height == sourceTexture.height,
                  let commandBuffer = commandQueue.makeCommandBuffer(),
                  let blit = commandBuffer.makeBlitCommandEncoder() else {
                return
            }
            blit.copy(
                from: sourceTexture,
                sourceSlice: 0,
                sourceLevel: 0,
                sourceOrigin: .init(x: 0, y: 0, z: 0),
                sourceSize: .init(
                    width: sourceTexture.width,
                    height: sourceTexture.height,
                    depth: 1
                ),
                to: drawable.texture,
                destinationSlice: 0,
                destinationLevel: 0,
                destinationOrigin: .init(x: 0, y: 0, z: 0)
            )
            blit.endEncoding()
            if !hasCompletedFrame {
                commandBuffer.addCompletedHandler { [weak self] buffer in
                    guard buffer.status == .completed, let self,
                          !self.stopped.withLock({ $0 }) else { return }
                    Lifecycle.queue.async { [weak self] in
                        guard let self, !self.stopped.withLock({ $0 }), !self.hasCompletedFrame,
                              self.metalLayer.superlayer === self.rootLayer else { return }
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self.rootLayer.contents = nil
                        self.rootLayer.sublayerTransform = CATransform3DIdentity
                        self.rootLayer.filters = nil
                        self.outgoingLayers.forEach { $0.removeFromSuperlayer() }
                        self.outgoingLayers.removeAll()
                        self.metalLayer.opacity = 1
                        self.tintLayer.opacity = 1
                        CATransaction.commit()
                        CATransaction.flush()
                        self.firstBlitCompleted.withLock { $0 = true }
                        WallpaperState.shared.publishHostLiveness()
                    }
                }
            }
            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }

    static func updateMediaFraming(_ entry: VideoEntry, in root: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let transform = framingTransform(entry, in: root.bounds, scaling: entry.scaling)
        root.sublayerTransform = CATransform3DMakeAffineTransform(transform)
        // Filter the poster and the video as one surface. The incoming Scene
        // takes over filtering on its own Metal layer on its first frame.
        root.filters = colorAdjustmentFilters(for: entry)
        for case let layer as AVSampleBufferDisplayLayer in root.sublayers ?? [] {
            layer.videoGravity = RemoteSceneBridge.videoGravity(for: entry.scaling)
        }
        CATransaction.commit()
        CATransaction.flush()
    }

    private static func framingTransform(
        _ presentation: VideoEntry?, in bounds: CGRect, scaling: String?
    ) -> CGAffineTransform {
        WallpaperSurfaceGeometry.framingTransform(
            bounds: bounds, free: scaling == "free",
            horizontal: presentation?.horizontalPosition ?? 0,
            vertical: presentation?.verticalPosition ?? 0,
            zoom: presentation?.zoom ?? 1, flipped: presentation?.isFlippedHorizontally ?? false
        )
    }

    private static func applyPresentation(
        _ presentation: VideoEntry?,
        to contentLayer: WallpaperSceneLayer,
        tintLayer: CALayer,
        in root: CALayer,
        scaling: String?
    ) {
        contentLayer.scaling = scaling
        contentLayer.horizontal = presentation?.horizontalPosition ?? 0
        contentLayer.vertical = presentation?.verticalPosition ?? 0
        contentLayer.zoom = presentation?.zoom ?? 1
        contentLayer.flipped = presentation?.isFlippedHorizontally ?? false
        contentLayer.layout(in: root.bounds, scale: root.contentsScale)
        contentLayer.filters = colorAdjustmentFilters(for: presentation)

        let strength = (presentation?.tintStrength ?? 0).clamped(to: 0 ... 1)
        tintLayer.frame = root.bounds
        tintLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        tintLayer.backgroundColor = color(from: presentation?.tintHex ?? "#000000")
            .copy(alpha: strength)
    }

    private static func colorAdjustmentFilters(for presentation: VideoEntry?) -> [CIFilter] {
        WallpaperFilterPipeline.filters(
            forPreset: presentation?.imageFilter ?? "none",
            strength: presentation?.imageFilterStrength ?? 1,
            brightness: presentation?.brightness ?? 0,
            contrast: presentation?.contrast ?? 1,
            saturation: presentation?.saturation ?? 1,
            hueShift: presentation?.hueShift ?? 0
        )
    }

    private static func color(from hex: String) -> CGColor {
        guard hex.count == 7, hex.first == "#",
              let rgb = UInt32(hex.dropFirst(), radix: 16) else {
            return CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        }
        return CGColor(
            red: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1
        )
    }

    deinit {
        stop()
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, self))
    }
}
