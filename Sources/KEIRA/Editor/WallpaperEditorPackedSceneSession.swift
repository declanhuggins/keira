import SwiftUI
import UniformTypeIdentifiers

@Observable @MainActor
final class PackedSceneSession {
    typealias Layer = EditorSceneLayout.Layer
    let copy: EditorSceneCopy
    let store: WallpaperStore
    let preview = EditorScenePreview()
    @ObservationIgnored var makeRenderer: () -> PreviewSceneSession = { PreviewSceneSession() }
    var title: String
    private(set) var layers: [Layer]
    var selection: Int?
    private(set) var soloID: Int? {
        didSet { preview.soloID = soloID }
    }
    var saved: [Layer]?
    var savedTitle: String
    var message = ""
    private var previousEdit: (String, Date)?
    @ObservationIgnored weak var editor: EditorSession?
    @ObservationIgnored private var nextID: Int
    @ObservationIgnored private var reserved: Set<Int>

    init(copy: EditorSceneCopy, store: WallpaperStore, editor: EditorSession) {
        self.copy = copy
        self.store = store
        self.editor = editor
        let initialTitle = String(copy.source.title.prefix(100)) + " — Edit"
        title = initialTitle
        savedTitle = initialTitle
        let initial = copy.scene.layers
        layers = initial
        nextID = initial.count
        reserved = Set(initial.compactMap(\.objectID) + initial.compactMap(\.parentID))
        selection = initial.last(where: { $0.origin != nil && !$0.child && $0.visible != false &&
            ["image", "text", "model"].contains($0.kind) && !$0.name.localizedCaseInsensitiveContains("composition")
            && !$0.name.localizedCaseInsensitiveContains("post-processing") })?.id
            ?? initial.last(where: { $0.origin != nil && !$0.child })?.id ?? initial.last?.id
    }

    var dirty: Bool { layers != (saved ?? copy.scene.layers) || title != savedTitle }
    var selected: Layer? { layers.first { $0.id == selection } }
    var canInsert: Bool { layers.count < 2048 }
    var canRemove: Bool {
        guard let selected, layers.count > 1 else { return false }
        guard let id = selected.objectID else { return true }
        return !layers.contains { $0.parentID == id }
    }

    func startPreview() {
        preview.start(copy: copy, store: store, layers: layers, renderer: makeRenderer())
        preview.setInteractive(editor?.interactive == true, layers: layers)
    }

    private func commit(_ value: [Layer], select id: Int?, action: String, key: String? = nil) {
        guard let editor, !editor.busy, layers != value else { return }
        let old = layers, oldSelection = selection
        let undo = editor.undo
        let grouping = !undo.isUndoing && !undo.isRedoing
        let now = Date()
        let coalescing = previousEdit.map { key == $0.0 && ($0.0.hasPrefix("drag-") || now.timeIntervalSince($0.1) < 0.45) } ?? false
        if !grouping || !coalescing {
            if grouping { undo.beginUndoGrouping() }
            undo.registerUndo(withTarget: self) { target in target.commit(old, select: oldSelection, action: action) }
            undo.setActionName(action)
            if grouping { undo.endUndoGrouping() }
        }
        previousEdit = key.map { ($0, now) }
        layers = value
        if let soloID, !value.contains(where: { $0.id == soloID }) { self.soloID = nil }
        selection = id
        message = ""
        editor.window?.isDocumentEdited = dirty
        preview.request(value)
    }

    func change(_ item: Layer, key: String? = nil) {
        guard let index = layers.firstIndex(where: { $0.id == item.id }), layers[index] != item else { return }
        var value = layers
        value[index] = item
        commit(value, select: item.id, action: "Edit Layer", key: key)
    }

    func binding<T>(_ item: Layer, _ field: WritableKeyPath<Layer, T>) -> Binding<T> {
        Binding(get: { (self.layers.first { $0.id == item.id } ?? item)[keyPath: field] }, set: { value in
            guard var next = self.layers.first(where: { $0.id == item.id }) else { return }
            next[keyPath: field] = value
            self.change(next, key: "\(item.id)-\(field)")
        })
    }

    func binding<T>(_ item: Layer, _ field: WritableKeyPath<Layer, T?>, fallback: T) -> Binding<T> {
        let source = binding(item, field)
        return Binding(get: { source.wrappedValue ?? fallback }, set: { source.wrappedValue = $0 })
    }

    func insert(asset: EditorSceneAsset? = nil, duplicate: Layer? = nil) {
        guard canInsert else { return }
        var objectID = 1
        while reserved.contains(objectID) { objectID += 1 }
        reserved.insert(objectID)
        var layer = copy.scene.newLayer(id: nextID, objectID: objectID, asset: asset)
        if var duplicate {
            duplicate.id = nextID
            duplicate.objectID = objectID
            duplicate.name = String(duplicate.name.prefix(100)) + " Copy"
            if let point = duplicate.origin { duplicate.origin = CGPoint(x: point.x + 24, y: point.y - 24) }
            layer = duplicate
        }
        nextID += 1
        commit(layers + [layer], select: layer.id, action: duplicate == nil ? "Add Layer" : "Duplicate Layer")
    }

    func chooseImage() {
        guard let editor, !editor.busy, canInsert else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        editor.busy = true
        Task {
            do {
                let asset = try await Task.detached(priority: .userInitiated) { try EditorSceneAsset(url: url) }.value
                try EditorSceneAsset.validate(layers.compactMap(\.asset) + [asset])
                editor.busy = false
                insert(asset: asset)
            } catch {
                editor.busy = false
                editor.present(error)
            }
        }
    }

    func remove() {
        guard canRemove, let index = layers.firstIndex(where: { $0.id == selection }) else { return }
        var next = layers
        next.remove(at: index)
        commit(next, select: next[min(index, next.count - 1)].id, action: "Delete Layer")
    }

    func move(_ offset: Int) {
        guard let index = layers.firstIndex(where: { $0.id == selection }),
              layers.indices.contains(index + offset) else { return }
        var next = layers
        next.swapAt(index, index + offset)
        commit(next, select: selection, action: "Reorder Layer")
    }

    func reorder(from offsets: IndexSet, to destination: Int) {
        guard !offsets.isEmpty, offsets.allSatisfy(layers.indices.contains),
              (0...layers.count).contains(destination) else { return }
        // The list shows the front layer first. The Scene draws it last.
        var rows = Array(layers.reversed())
        rows.move(fromOffsets: offsets, toOffset: destination)
        commit(Array(rows.reversed()), select: selection, action: "Reorder Layers")
    }

    func toggleSolo(_ id: Int) {
        guard layers.contains(where: { $0.id == id && $0.kind != "sound" }) else { return }
        soloID = soloID == id ? nil : id
        preview.request(layers)
    }

    func publish(afterSaving: (() -> Void)? = nil) {
        guard let editor, !editor.busy else { return }
        editor.busy = true
        message = "Saving a local Scene…"
        let root = KEIRAFileSystemPaths.current.importedWallpapersRoot
        let edits = layers, name = title
        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) { [copy] in
                    try copy.publish(edits, title: name, into: root)
                }.value
                saved = edits
                savedTitle = name
                previousEdit = nil
                editor.window?.isDocumentEdited = false
                if store.isRefreshing { await store.refreshAndWait() }
                store.refresh()
                message = "Added “\(name)” to your library."
                editor.busy = false
                afterSaving?()
            } catch {
                message = ""
                editor.busy = false
                editor.present(error)
            }
        }
    }
}
