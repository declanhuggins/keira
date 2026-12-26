import SwiftUI
import CoreImage
import IOSurface

/// The editor owns one muted, isolated renderer. Finish each project switch
/// before issuing another, keeping just the newest edit while a frame is in flight.
@Observable @MainActor
final class EditorScenePreview {
    private(set) var view: LiveSceneView?
    private(set) var error: String?
    private(set) var updating = false
    private(set) var paused = false
    @ObservationIgnored var soloID: Int?
    @ObservationIgnored var options: EditorSceneOptions?
    @ObservationIgnored private var interactive = false
    @ObservationIgnored private var pointerEnabled = false
    @ObservationIgnored private var pressed = false
    @ObservationIgnored private var lastPoint = CGPoint(x: 0.5, y: 0.5)

    @ObservationIgnored private var session: PreviewSceneSession?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pending: [EditorSceneLayout.Layer]?
    @ObservationIgnored private var project: WallpaperProject?
    @ObservationIgnored private var surfaceID: UInt32?
    @ObservationIgnored private var rendered: (image: CIImage, layers: [EditorSceneLayout.Layer], options: EditorSceneOptions?)?

    @ObservationIgnored private var copy: EditorSceneCopy?
    @ObservationIgnored private weak var store: WallpaperStore?

    func start(copy: EditorSceneCopy, store: WallpaperStore, layers: [EditorSceneLayout.Layer],
               renderer: PreviewSceneSession = PreviewSceneSession()) {
        stop()
        guard store.settings.enablesExperimentalSceneRuntime else { return }
        self.copy = copy
        self.store = store
        session = renderer
        renderer.runtime.onRuntimeFailure = { [weak self, weak renderer] failure in
            guard let self, let renderer, self.session === renderer else { return }
            self.stop()
            self.error = failure.localizedDescription
        }
        request(layers)
    }

    func request(_ layers: [EditorSceneLayout.Layer]) {
        guard let session, let copy, let store, store.settings.enablesExperimentalSceneRuntime else { return }
        pending = layers
        guard task == nil else { return }
        updating = true
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.session === session {
                    self.updating = false
                    self.task = nil
                }
            }
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            let size = copy.scene.size
            let factor = 1440 / max(size.width, size.height)
            let pixels = CGSize(width: max(320, (size.width * factor).rounded()),
                                height: max(320, (size.height * factor).rounded()))
            while !Task.isCancelled, self.session === session, let edits = self.pending {
                self.pending = nil
                var candidate: WallpaperProject?
                defer { if let candidate { try? FileManager.default.removeItem(at: candidate.directoryURL) } }
                do {
                    let soloID = self.soloID, freeze = !self.interactive, options = self.options
                    let build = Task.detached(priority: .userInitiated) {
                        try copy.publish(edits, title: "Editor Preview", into: root, soloID: soloID,
                                         freezeParallax: freeze, options: options)
                    }
                    let next = try await withTaskCancellationHandler {
                        try await build.value
                    } onCancel: { build.cancel() }
                    candidate = next
                    try Task.checkCancellation()
                    let surface = try await session.start(next, store: store, size: pixels,
                                                          pointer: self.pointerEnabled, editor: true)
                    try Task.checkCancellation()
                    guard self.session === session else { return }
                    let id = IOSurfaceGetID(surface)
                    if self.surfaceID != id {
                        if let view = self.view { view.display(surface) }
                        else { self.view = try LiveSceneView(surface: surface, rect: CGRect(origin: .zero, size: pixels)) }
                        self.surfaceID = id
                    }
                    if let old = self.project { try? FileManager.default.removeItem(at: old.directoryURL) }
                    self.project = next
                    self.rendered = soloID == nil ? (CIImage(ioSurface: surface), edits, options) : nil
                    if self.pointerEnabled {
                        session.runtime.previewPointer(self.lastPoint, phase: self.pressed ? "down" : "move")
                    }
                    candidate = nil
                    self.error = nil
                    if self.paused && self.pending == nil { session.runtime.pause() }
                } catch {
                    guard !Task.isCancelled, self.session === session else { return }
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func setInteractive(_ enabled: Bool, layers: [EditorSceneLayout.Layer]) {
        guard enabled != interactive else { return }
        interactive = enabled
        if enabled {
            if paused { togglePlayback() }
            // Arm the private pointer channel once, on first explicit use.
            pointerEnabled = true
        } else {
            resetPointer()
        }
        request(layers)
    }

    func pointer(_ point: CGPoint, phase: String) {
        guard interactive else { return }
        if phase == "down" { pressed = true }
        if phase == "up" {
            guard pressed else { return }
            pressed = false
        }
        lastPoint = point
        session?.runtime.previewPointer(point, phase: phase)
    }

    func resetPointer() {
        if pressed { session?.runtime.previewPointer(lastPoint, phase: "up") }
        pressed = false
        lastPoint = CGPoint(x: 0.5, y: 0.5)
        if pointerEnabled { session?.runtime.previewPointer(lastPoint, phase: "move") }
    }

    /// Do not publish the previous frame during a rebuild, solo isolation or a
    /// transient animation scrub. The starter thumbnail remains the fallback.
    func poster(for layers: [EditorSceneLayout.Layer]) -> CIImage? {
        guard !updating, error == nil, soloID == nil, let rendered,
              rendered.layers == layers, rendered.options == options else { return nil }
        return rendered.image
    }

    func togglePlayback() {
        guard let session else { return }
        paused.toggle()
        if paused { session.runtime.pause() } else { session.runtime.play() }
    }

    func stop() {
        interactive = false
        pointerEnabled = false
        pressed = false
        lastPoint = CGPoint(x: 0.5, y: 0.5)
        task?.cancel()
        task = nil
        session?.runtime.onRuntimeFailure = nil
        session?.runtime.stopAndRelease()
        session = nil
        pending = nil
        copy = nil
        if let project { try? FileManager.default.removeItem(at: project.directoryURL) }
        project = nil
        view?.isPaused = true
        view = nil
        surfaceID = nil
        rendered = nil
        error = nil
        paused = false
        updating = false
    }
}

struct EditorSceneSurface: NSViewRepresentable {
    let view: LiveSceneView
    func makeNSView(context: Context) -> LiveSceneView { view }
    func updateNSView(_ nsView: LiveSceneView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveSceneView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
