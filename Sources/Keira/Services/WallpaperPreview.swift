import AppKit
import CoreImage
import IOSurface
import MetalKit

enum SceneOutputError: LocalizedError {
    case disabled, surface, unsupported, encoding, stalled
    var errorDescription: String? {
        switch self {
        case .disabled: "Enable Scene playback in Settings before previewing or exporting a Scene."
        case .surface: "The Scene renderer did not return a live frame. Check the bundled renderer and assets."
        case .unsupported: "Choose a supported wallpaper with an available source file."
        case .encoding: "Could not write the video. Check available disk space and output permissions."
        case .stalled: "The encoder stopped accepting frames."
        }
    }
}

/// Each consumer owns its helper. No desktop, playlist, audio capture or native provider is attached.
@MainActor
final class PreviewSceneSession {
    let runtime: SceneRuntimeManager
    init(runtime: SceneRuntimeManager = SceneRuntimeManager()) { self.runtime = runtime }

    func start(_ project: WallpaperProject, store: WallpaperStore, size: CGSize, pointer: Bool = false, editor: Bool = false) async throws -> IOSurfaceRef {
        let settings = store.settings
        guard settings.enablesExperimentalSceneRuntime else { throw SceneOutputError.disabled }
        guard project.kind == .scene, project.canApply else { throw SceneOutputError.unsupported }
        let presentation = store.presentation(for: project)
        try await runtime.apply(
            project: project, runtimePath: settings.sceneRuntimeApplicationPath,
            assetsPath: settings.sceneAssetsDirectoryPath, customLibraryRoots: settings.customLibraryRoots,
            frameRate: 30, quality: settings.quality, sceneQualityOptions: settings.sceneQualityOptions,
            renderResolutionScale: .native, scaling: presentation.scaling, muted: true,
            allowsInteraction: false, allowsAudioResponse: false, allowsSceneScripts: !editor && settings.allowsSceneScripts,
            userProperties: store.propertyValues[project.id] ?? [:], presentation: presentation,
            renditionPixelSize: size, previewSurface: true,
            // The editor's explicit Interactive mode consents only to events
            // inside its canvas. Global desktop tracking stays disabled.
            previewPointer: pointer && (editor || settings.allowsInteraction)
        )
        try Task.checkCancellation()
        guard let id = runtime.previewSurfaceID, id != 0, let surface = IOSurfaceLookup(id),
              IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA,
              IOSurfaceGetWidth(surface) == Int(size.width), IOSurfaceGetHeight(surface) == Int(size.height)
        else { throw SceneOutputError.surface }
        return surface
    }
}

@MainActor
final class LiveSceneView: MTKView {
    private let context: CIContext
    private let queue: MTLCommandQueue
    private var source: CIImage
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    init(surface: IOSurfaceRef, rect: CGRect) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue() else {
            throw SceneOutputError.surface
        }
        self.queue = queue
        context = CIContext(mtlDevice: gpu, options: [.cacheIntermediates: false])
        source = CIImage(ioSurface: surface)
        super.init(frame: rect, device: gpu)
        framebufferOnly = false
        preferredFramesPerSecond = 30
        autoresizingMask = [.width, .height]
    }

    required init(coder: NSCoder) { fatalError("Programmatic only") }

    func display(_ surface: IOSurfaceRef) {
        source = CIImage(ioSurface: surface)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let drawable = currentDrawable, let buffer = queue.makeCommandBuffer() else { return }
        let target = CGRect(origin: .zero, size: drawableSize)
        let image = source.transformed(by: CGAffineTransform(
            scaleX: target.width / source.extent.width, y: target.height / source.extent.height
        ))
        context.render(image, to: drawable.texture, commandBuffer: buffer, bounds: target, colorSpace: colorSpace)
        buffer.present(drawable)
        buffer.commit()
    }
}

@MainActor
private final class PreviewWindow: NSWindow {
    var onPointer: ((CGPoint, String) -> Void)?
    var immersive = false
    private var lastPointerTime = 0.0
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if immersive && event.type == .keyDown && event.keyCode == 53 { close(); return }
        if let onPointer, let view = contentView, event.window === self, !view.bounds.isEmpty {
            let phase: String?
            switch event.type {
            case .mouseMoved, .leftMouseDragged: phase = "move"
            case .leftMouseDown: phase = "down"
            case .leftMouseUp: phase = "up"
            default: phase = nil
            }
            if let phase, phase != "move" || event.timestamp - lastPointerTime >= 1.0 / 60 {
                let point = event.locationInWindow
                if phase == "up" || view.frame.contains(point) {
                    let x = min(1, max(0, point.x / view.bounds.width))
                    let y = min(1, max(0, 1 - point.y / view.bounds.height))
                    lastPointerTime = event.timestamp
                    onPointer(CGPoint(x: x, y: y), phase)
                }
            }
        }
        super.sendEvent(event)
    }
}

@MainActor
final class WallpaperPreview: NSObject, NSWindowDelegate {
    private static var openWindows: [ObjectIdentifier: WallpaperPreview] = [:]
    private let window: PreviewWindow
    private let host: RendererHostView
    private var scene: PreviewSceneSession?
    private var startTask: Task<Void, Never>?
    private var size = CGSize(width: 1280, height: 720)

    static func show(_ project: WallpaperProject, store: WallpaperStore, immersive: Bool = false) {
        let controller = WallpaperPreview()
        openWindows[ObjectIdentifier(controller)] = controller
        if immersive, let screen = NSScreen.main {
            let window = controller.window
            window.immersive = true
            window.styleMask = .borderless
            window.level = .floating
            window.setFrame(screen.frame, display: true)
            window.backgroundColor = .black
            // The app stays below macOS security surfaces. Esc and switching apps end the session.
            let ratio = screen.frame.width / screen.frame.height
            controller.size = CGSize(width: min(1920, max(320, (1080 * ratio).rounded())),
                                     height: min(1920, max(320, (1920 / ratio).rounded())))
            if ratio <= 16.0 / 9 { controller.size.height = 1080 }
            else { controller.size.width = 1920 }
        }
        controller.open(project, store: store)
    }

    override init() {
        let rect = CGRect(x: 0, y: 0, width: 800, height: 450)
        host = RendererHostView(frame: rect)
        window = PreviewWindow(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = host
        window.contentAspectRatio = rect.size
        window.contentMinSize = NSSize(width: 320, height: 180)
        window.center()
        let offset = CGFloat(Self.openWindows.count % 8) * 22
        window.setFrameOrigin(NSPoint(x: window.frame.minX + offset, y: window.frame.minY - offset))
    }

    private func open(_ project: WallpaperProject, store: WallpaperStore) {
        window.title = project.title
        window.subtitle = "Live Preview · Muted"
        window.acceptsMouseMovedEvents = store.settings.allowsInteraction
        window.makeKeyAndOrderFront(nil)
        startTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                guard project.canApply else { throw SceneOutputError.unsupported }
                let presentation = store.presentation(for: project)
                let failure: @MainActor (Error) -> Void = { [weak self] in self?.fail($0) }
                if project.kind == .scene {
                    let session = PreviewSceneSession()
                    scene = session
                    session.runtime.onRuntimeFailure = failure
                    window.subtitle = "Preparing Scene…"
                    let surface = try await session.start(project, store: store, size: size, pointer: true)
                    if store.settings.allowsInteraction {
                        window.onPointer = { [weak session] point, phase in
                            session?.runtime.previewPointer(point, phase: phase)
                        }
                    }
                    try Task.checkCancellation()
                    window.contentView = try LiveSceneView(surface: surface, rect: host.bounds)
                    window.subtitle = "Live Preview · Muted"
                    return
                }
                guard let url = project.entryURL else { throw SceneOutputError.unsupported }
                let renderer: any WallpaperRenderer
                switch project.kind {
                case .image: renderer = try ImageWallpaperRenderer(url: url, scaling: presentation.scaling)
                case .video:
                    renderer = try VideoWallpaperRenderer(url: url, scaling: presentation.scaling,
                        muted: true, preferredMaximumResolution: size, playbackFailureHandler: failure)
                case .web:
                    renderer = WebWallpaperRenderer(entryURL: url, projectDirectoryURL: project.directoryURL,
                        frameRate: 30, muted: true, userProperties: store.propertyValues[project.id] ?? [:],
                        propertyDefinitions: project.properties, initialViewportSize: host.bounds.size,
                        rendererFailureHandler: failure)
                default: throw SceneOutputError.unsupported
                }
                host.install(renderer, playing: true, presentation: presentation)
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func fail(_ error: Error) {
        guard Self.openWindows[ObjectIdentifier(self)] != nil, window.attachedSheet == nil else { return }
        NSAlert(error: error).beginSheetModal(for: window) { [weak self] _ in self?.window.close() }
    }

    func windowDidResignKey(_ notification: Notification) {
        if window.immersive && window.attachedSheet == nil { window.close() }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        host.pause()
        scene?.runtime.pause()
        (window.contentView as? LiveSceneView)?.isPaused = true
    }
    func windowDidDeminiaturize(_ notification: Notification) {
        host.play()
        scene?.runtime.play()
        (window.contentView as? LiveSceneView)?.isPaused = false
    }
    func windowWillClose(_ notification: Notification) {
        startTask?.cancel()
        host.stopAndRelease()
        scene?.runtime.stopAndRelease()
        window.contentView = nil
        Self.openWindows[ObjectIdentifier(self)] = nil
    }
}
