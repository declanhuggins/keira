import AppKit
import Observation
import WebKit

@Observable @MainActor
final class EditorWebSession {
    private(set) var project: EditorWebProject
    private(set) var selected: String
    private(set) var text = ""
    private(set) var fileError = ""
    private(set) var changes = EditorWebProject.Changes()
    private(set) var preview: EditorWebPreview?
    private(set) var renderer: WebWallpaperRenderer?
    private(set) var running = false
    private(set) var paused = false
    private(set) var output: URL?
    var status = ""
    var diagnostic = ""
    enum Mode: String, CaseIterable { case code = "Code", split = "Split", preview = "Preview" }
    var mode = Mode.split
    var fps = 30
    var liveReload = false
    var showTranslations = false
    private(set) var inspecting = false
    @ObservationIgnored private weak var inspectionView: WKWebView?
    var tests: [String: JSONValue] = [:] {
        didSet { renderer?.applyUserProperties(tests) }
    }

    @ObservationIgnored private weak var editor: EditorSession?
    @ObservationIgnored private var saved = EditorWebProject.Changes()
    @ObservationIgnored private var rendered = EditorWebProject.Changes()
    @ObservationIgnored private var original = ""
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var reload: Task<Void, Never>?

    init(project: EditorWebProject, editor: EditorSession) {
        self.project = project
        self.editor = editor
        selected = project.entry
        select(selected)
    }

    var dirty: Bool { changes != saved }
    var title: String { preview?.project.title ?? project.title }
    var stale: Bool { renderer != nil && rendered != changes }
    var controls: [WallpaperProperty] {
        (preview?.project.properties ?? []).filter {
            switch $0.kind {
            case .bool, .slider, .combo, .text, .color: true
            default: false
            }
        }
    }

    func select(_ name: String) {
        guard project.sources.contains(name) else { return }
        selected = name
        do {
            original = try project.read(name)
            text = changes[name] ?? original
            fileError = ""
        } catch {
            text = ""
            fileError = error.localizedDescription
        }
    }

    @discardableResult
    func edit(_ value: String, in name: String) -> Bool {
        guard editor?.busy == false, name == selected, fileError.isEmpty else { return false }
        let remaining = EditorWebProject.bufferLimit - changes.reduce(0) {
            $0 + ($1.key == name ? 0 : $1.value.utf8.count)
        }
        guard value.utf8.count <= min(remaining, EditorWebProject.fileLimit) else {
            status = "Keep edited sources within 2 MiB each and 16 MiB total."
            return false
        }
        text = value
        changes[name] = value == original ? nil : value
        editor?.updateWindow()
        status = ""
        reload?.cancel()
        if liveReload, renderer != nil {
            reload = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(750))
                guard !Task.isCancelled, let self, self.liveReload else { return }
                self.run(reveal: false)
            }
        }
        return true
    }

    func setInspection(_ enabled: Bool) {
        inspecting = enabled && renderer != nil
        inspectionView?.isInspectable = inspecting
    }

    private func releasePreview() {
        setInspection(false)
        inspectionView = nil
        renderer?.stopAndRelease()
        renderer = nil
    }

    /// Imported scripts never run as a side effect of refreshing the folder,
    /// even when the previous preview used Live Reload.
    func reloadFromDisk() async {
        guard let editor, editor.web === self, !editor.busy, project.sourceURL != nil else { return }
        editor.busy = true
        defer { editor.busy = false }
        stop()
        status = "Reading project folder…"
        do {
            let next = try await Task.detached(priority: .userInitiated) { [project, changes] in
                try project.refreshed(keeping: changes)
            }.value
            guard editor.web === self else { return }
            project = next
            select(next.sources.contains(selected) ? selected : next.entry)
            if mode == .preview { mode = .split }
            output = nil
            status = "Reloaded files. Review the sources before pressing Run."
            editor.updateWindow()
        } catch {
            status = error.localizedDescription
        }
    }

    func stop() {
        preparation?.cancel()
        reload?.cancel()
        releasePreview()
        preview = nil
        paused = false
        running = false
        liveReload = false
        tests.removeAll()
        diagnostic = ""
    }

    func run(reveal: Bool = true) {
        guard editor?.busy == false else { return }
        if reveal && mode == .code { mode = .split }
        preparation?.cancel()
        reload?.cancel()
        diagnostic = ""
        running = true
        let snapshot = changes
        let build = Task.detached(priority: .userInitiated) { [project] in try project.preview(snapshot) }
        preparation = Task { [weak self] in
            do {
                let next = try await withTaskCancellationHandler {
                    try await build.value
                } onCancel: { build.cancel() }
                guard !Task.isCancelled, let self, let url = next.project.entryURL else { return }
                let item = next.project
                self.releasePreview()
                if self.preview?.project.properties != item.properties { self.tests = [:] }
                self.preview = next
                self.rendered = snapshot
                self.paused = false
                self.renderer = WebWallpaperRenderer(
                    entryURL: url, projectDirectoryURL: item.directoryURL,
                    frameRate: self.fps, muted: true, userProperties: self.tests,
                    propertyDefinitions: item.properties, initialViewportSize: CGSize(width: 640, height: 360),
                    supportsAudioResponse: item.supportsAudioResponse,
                    systemAudioCaptureEnabled: false, mediaIntegrationEnabled: false,
                    rendererFailureHandler: { [weak self] error in self?.diagnostic = error.localizedDescription },
                    fileLoadHandler: { [weak self] view, url, root in
                        guard let self, self.preview?.project.directoryURL == root else { return }
                        self.inspectionView = view
                        view.isInspectable = self.inspecting
                        _ = EditorWebDiagnostics(self, view: view)
                        view.loadFileURL(url, allowingReadAccessTo: root)
                    }
                )
                self.editor?.updateWindow()
                self.running = false
            } catch {
                guard !Task.isCancelled else { return }
                self?.running = false
                self?.diagnostic = error.localizedDescription
            }
        }
    }

    func togglePause() {
        guard let renderer else { return }
        paused.toggle()
        if paused { renderer.pause() } else { renderer.play() }
    }

    func export(afterSaving: (() -> Void)? = nil) {
        guard let editor, !editor.busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Create a new folder with all \(project.files.count) project files. Review included files before sharing."
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        editor.busy = true
        let snapshot = changes
        Task {
            do {
                let poster = stale || !tests.isEmpty || !diagnostic.isEmpty ? nil : await renderer?.captureRepresentativeImageData()
                let folder = try await Task.detached(priority: .userInitiated) { [project] in
                    try project.export(snapshot, into: parent, poster: poster)
                }.value
                saved = snapshot
                output = folder
                editor.updateWindow()
                editor.onExport?(folder)
                status = "Exported \(folder.lastPathComponent)"
                editor.busy = false
                afterSaving?()
            } catch {
                editor.busy = false
                editor.present(error)
            }
        }
    }
}
