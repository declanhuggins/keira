import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class EditorSession {
    private(set) var project = EditorProject(scene: .example)
    var selectedID: UUID?
    var position = 0.0
    var started: Date?
    var documentID = UUID()
    var interactive = false
    var simulateAudio = false
    var propertyPreview: [String: JSONValue] = [:]
    var showNewScene = false
    var showSubmission = false
    var web: EditorWebSession? {
        willSet { if web !== newValue { web?.stop() } }
    }
    var showsInspector = true
    var showsTimeline = true
    var showCode = false
    var status = ""
    var renderError = ""
    var busy = false
    var file: URL?
    var packed: PackedSceneSession? {
        willSet {
            if newValue !== packed {
                layerClipboard = nil
                packed?.preview.stop()
            }
        }
    }
    @ObservationIgnored var layerClipboard: EditorLayerClipboard?
    @ObservationIgnored weak var library: WallpaperStore?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var onExport: (@MainActor (URL) -> Void)?
    @ObservationIgnored var getPoster: (() async throws -> Data?)?
    @ObservationIgnored let undo = UndoManager()
    @ObservationIgnored private var saved = EditorProject(scene: .example)
    @ObservationIgnored private var lastEdit: (key: String, when: Date)?

    init() {
        undo.levelsOfUndo = 40
        undo.groupsByEvent = false
        selectedID = project.scene.layers.first?.id
        saved = project
    }

    var selected: EditorLayer? { project.scene.layers.first { $0.id == selectedID } }
    var dirty: Bool { web?.dirty ?? packed?.dirty ?? (project != saved) }
    var playing: Bool { started != nil }
    var capacity: Bool { project.scene.layers.count < EditorProject.maxLayers }

    func cursor(at now: Date) -> Double {
        guard let started else { return position }
        return (position + max(0, now.timeIntervalSince(started)) / project.scene.duration).truncatingRemainder(dividingBy: 1)
    }

    func togglePlayback() {
        if playing { seek(cursor(at: Date())) }
        else { started = Date() }
    }

    func seek(_ value: Double) {
        started = nil
        position = min(1,max(0,value))
        lastEdit = nil
    }

    func present(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }

    func updateWindow() {
        window?.title = "Wallpaper Editor — " + (web?.title ?? packed?.title ?? file?.lastPathComponent ?? project.scene.title)
        window?.representedURL = file
        window?.isDocumentEdited = dirty
    }

    private func commit(_ value: EditorProject, selection: UUID?, action: String, coalesce: String? = nil) {
        guard value != project else { selectedID = selection; return }
        let now = Date()
        let coalescing = coalesce != nil && lastEdit?.key == coalesce && now.timeIntervalSince(lastEdit?.when ?? .distantPast) < 0.45
        if !coalescing || undo.isUndoing || undo.isRedoing {
            let old = project, id = selectedID
            let grouping = !undo.isUndoing && !undo.isRedoing
            if grouping { undo.beginUndoGrouping() }
            undo.registerUndo(withTarget: self) { session in
                session.commit(old, selection: id, action: action)
            }
            undo.setActionName(action)
            if grouping { undo.endUndoGrouping() }
        }
        lastEdit = coalesce.map { ($0, now) }
        project = value
        selectedID = selection
        status = ""
        updateWindow()
    }

    func change(_ action: String, key: String? = nil, _ body: (inout EditorScene) -> Void) {
        var value = project
        body(&value.scene)
        guard value.scene.title.utf8.count <= 512, value.scene.layers.allSatisfy(\.isValid) else {
            status = "Shorten this field. Titles and names allow 512 bytes, text allows 4,096."
            return
        }
        guard value.scene.controlCount <= ProjectParser.maximumPropertyCount else {
            status = "This project already has 512 playback controls."
            return
        }
        guard value.scene.layers.lazy.filter(\.usesGPU).count <= 12 else {
            status = "The project already uses 12 GPU layers."
            return
        }
        value.pruneAssets()
        commit(value, selection: selectedID, action: action, coalesce: key)
    }

    func edit(_ action: String, key: String? = nil, _ body: (inout EditorLayer) -> Void) {
        guard let i = project.scene.layers.firstIndex(where: { $0.id == selectedID }) else { return }
        change(action, key: key.map { "\(i):\($0)" }) { body(&$0.layers[i]) }
    }

    func setPose(_ pose: EditorPose, key: String? = nil) {
        guard pose.isValid, let layer = selected, !layer.locked else { return }
        if playing { seek(cursor(at: Date())) }
        guard layer.sample(position) != pose else { return }
        if layer.keys.count >= EditorProject.maxKeys && layer.keyIndex(at: position) == nil {
            status = "Remove a keyframe first."
            return
        }
        edit("Transform", key: key) { item in
            if item.keys.isEmpty { item.pose = pose }
            else { item.setKey(pose, at: position) }
        }
    }

    func setPuppetPreview(_ draft: EditorProject) {
        project = draft
        selectedID = nil
    }

    func applyPaintedMask(_ mask: EditorPaintedMask, to layerID: UUID) throws {
        let value = try project.applying(mask: mask, to: layerID)
        commit(value, selection: layerID, action: "Paint Mask")
    }

    func insert(_ layer: EditorLayer) {
        guard capacity else { return }
        var value = project
        value.scene.layers.insert(layer, at: 0)
        do {
            try value.validate()
            commit(value, selection: layer.id, action: "Add Layer")
        } catch { present(error) }
    }

    func duplicate() {
        guard var item = selected else { return }
        item.id = UUID()
        item.name += " Copy"
        item.locked = false
        insert(item)
    }

    // Cutting can prune a layer's last image or mask. Reattach just those
    // immutable assets and validate the complete insertion as one undo step.
    func pasteLayer(_ source: EditorProject) throws {
        guard capacity, var layer = source.scene.layers.first else { return }
        var value = project
        if let mask = source.scene.layers.dropFirst().first, let id = mask.asset,
           value.assets[id.uuidString] == nil {
            value.scene.layers.append(mask)
        }
        value.assets.merge(source.assets) { existing, _ in existing }
        layer.id = UUID()
        layer.locked = false
        for index in layer.keys.indices { layer.keys[index].id = UUID() }
        value.scene.layers.insert(layer, at: 0)
        try value.validate()
        commit(value, selection: layer.id, action: "Paste Layer")
    }

    func deleteLayer() {
        guard let i = project.scene.layers.firstIndex(where: { $0.id == selectedID && !$0.locked }) else { return }
        var value = project
        value.scene.layers.remove(at: i)
        value.pruneAssets()
        let layers = value.scene.layers
        commit(value, selection: layers.isEmpty ? nil : layers[min(i,layers.count-1)].id, action: "Remove Layer")
    }

    func toggleKey() {
        if playing { seek(cursor(at: Date())) }
        guard let layer = selected, !layer.locked else { return }
        if let index = layer.keyIndex(at: position) {
            edit("Remove Keyframe") { $0.removeKey(at: index) }
        } else {
            guard layer.keys.count < EditorProject.maxKeys else { status = "Maximum of 240 keyframes per layer."; return }
            edit("Add Keyframe") { $0.setKey($0.sample(position), at: position) }
        }
    }

    func moveKey(_ id: UUID, to time: Double) {
        guard let layer = selected, !layer.locked, !playing, time.isFinite,
              let index = layer.keys.firstIndex(where: { $0.id == id }) else { return }
        let value = min(1, max(0, time))
        guard !layer.keys.contains(where: { $0.id != id && abs($0.time - value) < 0.00001 }) else {
            status = "A keyframe already exists here."
            return
        }
        seek(value)
        edit("Move Keyframe") {
            $0.keys[index].time = value
            $0.keys.sort { $0.time < $1.time }
        }
    }

    func sceneBinding<T>(_ field: WritableKeyPath<EditorScene,T>) -> Binding<T> {
        Binding(get: { self.project.scene[keyPath: field] }, set: { value in
            if field == \EditorScene.duration && self.playing { self.seek(self.cursor(at: Date())) }
            self.change("Edit Canvas", key: String(describing: field)) { $0[keyPath: field] = value }
        })
    }
    func layerBinding<T>(_ layer: EditorLayer, _ field: WritableKeyPath<EditorLayer,T>) -> Binding<T> {
        Binding(get: { self.project.scene.layers.first { $0.id == layer.id }?[keyPath: field] ?? layer[keyPath: field] }, set: { value in
            guard self.selectedID == layer.id else { return }
            self.edit("Edit Layer", key: String(describing: field)) { $0[keyPath: field] = value }
        })
    }
    func poseBinding(_ layer: EditorLayer, _ field: WritableKeyPath<EditorPose,Double>) -> Binding<Double> {
        Binding(get: { (self.selected ?? layer).sample(self.position)[keyPath: field] }, set: { value in
            guard self.selectedID == layer.id, let current = self.selected else { return }
            if self.playing { self.seek(self.cursor(at: Date())) }
            var pose = current.sample(self.position)
            pose[keyPath: field] = value
            self.setPose(pose, key: String(describing: field))
        })
    }

    private var draftType: UTType { UTType(filenameExtension: "keira", conformingTo: .data) ?? .data }

    func save(as copy: Bool = false) -> Bool {
        var target = file
        if copy || target == nil {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [draftType]
            panel.nameFieldStringValue = "Wallpaper.keira"
            guard panel.runModal() == .OK, let location = panel.url else { return false }
            target = location
        }
        guard let target else { return false }
        do {
            try EditorFiles.save(project, at: target)
            saved = project
            file = target
            lastEdit = nil
            updateWindow()
            status = "Saved \(target.lastPathComponent)"
            return true
        } catch { present(error); return false }
    }

    static func replacementAlert(title: String, saveAction: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "If you don’t save, your changes will be lost."
        alert.addButton(withTitle: saveAction)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: "Don’t Save")
        discard.hasDestructiveAction = true
        discard.keyEquivalent = ""
        return alert
    }

    func confirmReplacement(afterSaving: (() -> Void)? = nil) -> Bool {
        guard !busy else { return false }
        guard dirty else { return true }
        if let web {
            let alert = Self.replacementAlert(title: "Export changes to “\(web.title)”?", saveAction: "Export…")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                web.export(afterSaving: afterSaving ?? { [weak self] in self?.window?.performClose(nil) })
            case .alertThirdButtonReturn: return true
            default: break
            }
            return false
        }
        if let packed {
            let alert = Self.replacementAlert(title: "Save “\(packed.title)” to your library?", saveAction: "Save Copy")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                packed.publish(afterSaving: afterSaving ?? { [weak self] in self?.window?.performClose(nil) })
            case .alertThirdButtonReturn: return true
            default: break
            }
            return false
        }
        let alert = Self.replacementAlert(title: "Save changes to “\(project.scene.title)”?", saveAction: "Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func newDocument(example: Bool = false) {
        guard confirmReplacement(afterSaving: { [weak self] in self?.newDocument(example: example) }) else { return }
        reset(EditorProject(scene: example ? .example : EditorScene()), url: nil)
    }

    private func reset(_ value: EditorProject, url: URL?) {
        layerClipboard = nil
        propertyPreview.removeAll()
        web = nil
        packed = nil
        undo.removeAllActions()
        seek(0)
        project = value
        selectedID = value.scene.layers.first?.id
        saved = value
        file = url
        documentID = UUID()
        interactive = false
        simulateAudio = false
        renderError = ""
        status = ""
        updateWindow()
    }

    func saveLayer() {
        guard let selectedID else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [draftType]
        panel.nameFieldStringValue = "Layer.keira"
        guard panel.runModal() == .OK, let location = panel.url else { return }
        guard location.standardizedFileURL != file?.standardizedFileURL else {
            present(EditorFailure("Choose a new file for this layer."))
            return
        }
        do {
            try EditorFiles.save(project.draft(for: selectedID), at: location)
            status = "Saved layer to \(location.lastPathComponent)"
        } catch { present(error) }
    }

    func openDraft(addLayers: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [draftType]
        panel.prompt = addLayers ? "Add Layers" : "Open Draft"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadDraft(url, addLayers: addLayers)
    }

    private func loadDraft(_ url: URL, addLayers: Bool) {
        guard !busy, addLayers || confirmReplacement(afterSaving: { [weak self] in
            self?.loadDraft(url, addLayers: false)
        }) else { return }
        let source = project
        busy = true
        Task {
            defer { busy = false }
            do {
                let value = try await Task.detached { try EditorFiles.load(url) }.value
                guard confirmShaders(value) else { return }
                if addLayers {
                    let combined = try await Task.detached(priority: .userInitiated) {
                        try source.addingLayers(from: value)
                    }.value
                    guard project == source else { throw EditorFailure("The draft changed. Try importing again.") }
                    commit(combined, selection: combined.scene.layers.first?.id, action: "Add Draft Layers")
                } else {
                    reset(value, url: url)
                }
            } catch { present(error) }
        }
    }

    private func confirmShaders(_ value: EditorProject) -> Bool {
        guard value.scene.layers.contains(where: { !$0.fragment.isEmpty }) else { return true }
        let alert = NSAlert()
        alert.messageText = "Open a draft containing GPU shaders?"
        alert.informativeText = "Only open projects from trusted creators. Custom shaders can place heavy demands on your GPU."
        alert.addButton(withTitle: "Open Draft")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func chooseMedia() {
        let panel = NSOpenPanel()
        panel.prompt = "Add Layers"
        panel.message = "Add images, MP4s, local image or video project.json files, OBJ, binary FBX or binary glTF models."
        panel.allowedContentTypes = [.png,.jpeg,.heic,.tiff,.webP,.mpeg4Movie,.json]
            + ["m4v","obj","glb","fbx"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        addFiles(panel.urls)
    }

    func create(_ start: EditorStart) {
        guard confirmReplacement(afterSaving: { [weak self] in self?.create(start) }) else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let imported = try await Task.detached(priority: .userInitiated) { try start.prepare() }.value
                try openProject(imported)
            } catch { present(error) }
        }
    }

    func importHTML(_ url: URL) {
        guard url.isFileURL, EditorWebProject.isHTML(url) else { return }
        let alert = NSAlert()
        alert.messageText = "Copy the contents of “\(url.deletingLastPathComponent().lastPathComponent)”?"
        alert.informativeText = "Use a dedicated Web project folder. Files and subfolders will be bundled with your export. Hidden items and node_modules are skipped. Review the files before sharing."
        alert.addButton(withTitle: "Import Folder")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        create(.web(url))
    }

    func importWallpaper() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .html]
        panel.prompt = "Import Project"
        panel.message = "Choose project.json or an HTML file in a dedicated Web project folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if EditorWebProject.isHTML(url) { return importHTML(url) }
        guard url.lastPathComponent.lowercased() == "project.json" else {
            present(EditorFailure("Choose the wallpaper’s project.json.")); return
        }
        editCopy(nil, manifest: url)
    }

    func editCopy(_ wallpaper: WallpaperProject?, manifest: URL? = nil,
                  completion: @escaping (Bool) -> Void = { _ in }) {
        guard confirmReplacement(afterSaving: { [weak self] in
            self?.editCopy(wallpaper, manifest: manifest, completion: completion)
        }) else { return }
        busy = true
        Task {
            var opened = false
            defer {
                busy = false
                completion(opened)
            }
            do {
                let imported = try await Task.detached(priority: .userInitiated) {
                    try EditorWallpaperImport.load(wallpaper, manifest: manifest)
                }.value
                opened = try openProject(imported)
            } catch { present(error) }
        }
    }

    @discardableResult
    func openProject(_ imported: EditorWallpaperImport) throws -> Bool {
        switch imported {
        case .packed(let copy):
            guard let library else { throw SceneOutputError.unsupported }
            reset(EditorProject(), url: nil)
            packed = PackedSceneSession(copy: copy, store: library, editor: self)
            updateWindow()
        case .web(let copy):
            reset(EditorProject(), url: nil)
            web = EditorWebSession(project: copy, editor: self)
            updateWindow()
        case .draft(let result):
            guard confirmShaders(result.project) else { return false }
            if result.skipped > 0 {
                let alert = NSAlert()
                alert.messageText = "Start a draft with \(result.project.scene.layers.count) layers?"
                alert.informativeText = "Skipped \(result.skipped) unsupported layers. Keira imports static text, loose images and video projects. Effects, scripts, audio and animation are omitted. Your original stays untouched."
                alert.addButton(withTitle: "Create Draft")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
            }
            reset(result.project, url: nil)
            saved = EditorProject()
            updateWindow()
        }
        return true
    }

    func addFiles(_ urls: [URL]) {
        guard !busy, !urls.isEmpty, urls.count + project.scene.layers.count <= EditorProject.maxLayers else { return }
        let current = project
        busy = true
        Task {
            defer { busy = false }
            do {
                let value = try await Task.detached(priority: .userInitiated) {
                    try urls.reduce(current) { try EditorMedia.adding($1, to: $0) }
                }.value
                guard project == current else { throw EditorFailure("The draft changed. Try importing again.") }
                commit(value, selection: value.scene.layers.first?.id, action: "Import Media")
            } catch { present(error) }
        }
    }

    var canExport: Bool {
        !project.scene.layers.isEmpty && !project.scene.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && renderError.isEmpty
    }

    func export() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Keira will create a new Web wallpaper folder here, with an editable copy of your draft."
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let value = project
        busy = true
        Task {
            defer { busy = false }
            do {
                let poster = try await getPoster?()
                let output = try await Task.detached(priority: .userInitiated) {
                    try EditorFiles.export(value, preview: poster, into: parent)
                }.value
                onExport?(output)
                status = "Exported \(output.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([output])
            } catch { present(error) }
        }
    }

    func closed() {
        layerClipboard = nil
        propertyPreview.removeAll()
        web = nil
        packed = nil
        started = nil
        getPoster = nil
        onExport = nil
        undo.removeAllActions()
    }
}
