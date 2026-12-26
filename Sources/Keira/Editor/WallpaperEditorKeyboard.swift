import AppKit

enum EditorLayerCommand: Equatable {
    case copy, cut, paste, duplicate, undo, redo, delete
    case nudge(Int, Int)

    var repeats: Bool {
        if case .nudge = self { return true }
        return false
    }

    @MainActor
    init?(_ event: NSEvent, responder: NSResponder?) {
        guard !(responder is NSText), !(responder is NSTextField),
              !(responder is NSTextInputClient && !(responder is NSView)) else { return nil }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == [.command, .shift], key == "z" { self = .redo; return }
        if flags == .command {
            switch key {
            case "c": self = .copy
            case "x": self = .cut
            case "v": self = .paste
            case "d": self = .duplicate
            case "z": self = .undo
            default: return nil
            }
            return
        }
        if flags.isEmpty, event.keyCode == 51 || event.keyCode == 117 { self = .delete; return }
        guard flags.isEmpty || flags == .shift else { return nil }
        // Lists and inspector controls own their plain arrow keys.
        var current = responder as? NSView
        while let view = current {
            if view is NSControl || view is NSCollectionView || view is NSTableView { return nil }
            current = view.superview
        }
        let distance = flags == .shift ? 10 : 1
        switch event.keyCode {
        case 123: self = .nudge(-distance, 0)
        case 124: self = .nudge(distance, 0)
        case 125: self = .nudge(0, -distance)
        case 126: self = .nudge(0, distance)
        default: return nil
        }
    }
}

/// The general pasteboard receives only an opaque ticket. Never decode
/// imported project data or run shaders based on clipboard contents.
struct EditorLayerClipboard {
    enum Snapshot {
        case draft(EditorProject)
        case packed(EditorSceneLayout.Layer)
    }

    static let type = NSPasteboard.PasteboardType("com.keiraengine.keira.editor.layer")
    let snapshot: Snapshot
    let token: String
    let revision: Int
}

@MainActor
extension EditorSession {
    var canDuplicateLayer: Bool {
        if let packed { return packed.canInsert && packed.selected != nil }
        return web == nil && capacity && selected != nil
    }

    var canDeleteLayer: Bool {
        if let packed { return packed.canRemove }
        return web == nil && selected?.locked == false
    }

    func performLayerCommand(_ command: EditorLayerCommand, pasteboard: NSPasteboard = .general) {
        guard web == nil, !busy, !interactive else { return }
        do {
            switch command {
            case .undo: if undo.canUndo { undo.undo() }
            case .redo: if undo.canRedo { undo.redo() }
            case .delete:
                guard canDeleteLayer else { return }
                if let packed { packed.remove() } else { deleteLayer() }
            case .duplicate:
                guard canDuplicateLayer else { return }
                if let packed {
                    if let layer = packed.selected { packed.insert(duplicate: layer) }
                } else { duplicate() }
            case .copy, .cut:
                let snapshot: EditorLayerClipboard.Snapshot
                if let packed {
                    guard let layer = packed.selected, command != .cut || packed.canRemove else { return }
                    snapshot = .packed(layer)
                } else {
                    guard let layer = selected, command != .cut || !layer.locked else { return }
                    snapshot = .draft(try project.draft(for: layer.id))
                }
                let token = UUID().uuidString
                pasteboard.clearContents()
                guard pasteboard.setString(token, forType: EditorLayerClipboard.type) else { return }
                layerClipboard = EditorLayerClipboard(snapshot: snapshot, token: token, revision: pasteboard.changeCount)
                if command == .cut {
                    if let packed { packed.remove() } else { deleteLayer() }
                }
            case .paste:
                guard let clip = layerClipboard, pasteboard.changeCount == clip.revision,
                      pasteboard.string(forType: EditorLayerClipboard.type) == clip.token else { return }
                switch clip.snapshot {
                case .draft(let source) where packed == nil: try pasteLayer(source)
                case .packed(let layer):
                    guard let packed, layer.parentID.map({ id in packed.layers.contains { $0.objectID == id } }) ?? true
                    else { return }
                    try EditorSceneAsset.validate((packed.layers + [layer]).flatMap(\.projectAssets))
                    packed.insert(duplicate: layer)
                default: return
                }
            case let .nudge(x, y):
                if let packed {
                    guard var layer = packed.selected, let point = layer.origin else { return }
                    let next = CGPoint(x: point.x + CGFloat(x), y: point.y + CGFloat(y))
                    guard abs(next.x) <= 16_777_216, abs(next.y) <= 16_777_216 else { return }
                    layer.origin = next
                    packed.change(layer, key: "nudge-\(layer.id)")
                } else if let layer = selected, !layer.locked {
                    if playing { seek(cursor(at: Date())) }
                    var pose = layer.sample(position)
                    pose.x += Double(x) * 100 / Double(project.scene.width)
                    pose.y -= Double(y) * 100 / Double(project.scene.height)
                    setPose(pose, key: "nudge-\(layer.id)")
                }
            }
        } catch {
            if let packed { packed.message = error.localizedDescription }
            else { status = error.localizedDescription }
        }
    }
}
