import AppKit
import XCTest
@testable import Keira

@MainActor
final class WallpaperEditorKeyboardTests: XCTestCase {
    func testRoutingProtectsTextAndListFocus() throws {
        func key(_ code: UInt16, _ value: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: 0, context: nil, characters: value,
                                         charactersIgnoringModifiers: value, isARepeat: false, keyCode: code))
        }
        let copy = try key(8, "c", .command)
        let up = try key(126, "", [.numericPad, .function, .shift])
        let redo = try key(6, "Z", [.command, .shift])
        XCTAssertNil(EditorLayerCommand(copy, responder: NSTextView()))
        XCTAssertNil(EditorLayerCommand(redo, responder: NSTextField()))
        XCTAssertNil(EditorLayerCommand(up, responder: NSTableView()))
        XCTAssertNil(EditorLayerCommand(up, responder: NSSlider()))
        XCTAssertEqual(EditorLayerCommand(copy, responder: NSTableView()), .copy)
        XCTAssertEqual(EditorLayerCommand(redo, responder: NSView()), .redo)
        XCTAssertEqual(EditorLayerCommand(up, responder: NSView()), .nudge(0, 10))
        XCTAssertNil(EditorLayerCommand(try key(8, "c", [.command, .option]), responder: nil))
    }

    func testUnsavedChangesLeaveDiscardOffTheReturnKey() {
        let alert = EditorSession.replacementAlert(title: "Save changes?", saveAction: "Save")
        XCTAssertEqual(alert.buttons.map(\.title), ["Save", "Cancel", "Don’t Save"])
        XCTAssertEqual(alert.buttons[1].keyEquivalent, "\u{1b}")
        XCTAssertTrue(alert.buttons[2].hasDestructiveAction)
        XCTAssertEqual(alert.buttons[2].keyEquivalent, "")
    }

    func testLayerCommandsRequireSelectionAndRespectLocks() {
        let session = EditorSession()
        XCTAssertTrue(session.canDuplicateLayer)
        XCTAssertTrue(session.canDeleteLayer)
        session.edit("Lock") { $0.locked = true }
        XCTAssertFalse(session.canDeleteLayer)
        XCTAssertTrue(session.canDuplicateLayer)
        session.selectedID = nil
        XCTAssertFalse(session.canDuplicateLayer)
        XCTAssertFalse(session.canDeleteLayer)
    }

    func testDraftClipboardSnapshotIsLocalAndUndoable() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = EditorSession()
        @MainActor func run(_ command: EditorLayerCommand) { editor.performLayerCommand(command, pasteboard: board) }
        let layer = try XCTUnwrap(editor.selected)
        run(.copy)
        XCTAssertNil(board.string(forType: .string))
        run(.nudge(1, 0))
        XCTAssertNotEqual(editor.selected, layer)
        run(.paste)
        let pasted = try XCTUnwrap(editor.selected)
        XCTAssertNotEqual(layer.id, pasted.id)
        XCTAssertEqual(layer.sample(0), pasted.sample(0))
        XCTAssertNotEqual(layer.keys.first?.id, pasted.keys.first?.id)
        run(.undo)
        XCTAssertEqual(editor.selectedID, layer.id)
        run(.redo)
        XCTAssertEqual(editor.selectedID, pasted.id)
        run(.cut)
        XCTAssertEqual(editor.project.scene.layers.count, 2)
        run(.paste)
        XCTAssertEqual(editor.project.scene.layers.count, 3)
        let other = EditorSession()
        other.performLayerCommand(.paste, pasteboard: board)
        XCTAssertEqual(other.project.scene.layers.count, 2)
        board.clearContents()
        board.setString("untrusted", forType: EditorLayerClipboard.type)
        run(.paste)
        XCTAssertEqual(editor.project.scene.layers.count, 3)
        editor.busy = true
        run(.undo)
        editor.busy = false
        editor.interactive = true
        run(.delete)
        XCTAssertEqual(editor.project.scene.layers.count, 3)
    }

    private func withPackedSession(_ body: @MainActor (EditorSession, PackedSceneSession) throws -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("guest", forKey: WorkshopAccess.preference)
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let store = WallpaperStore(settings: UserSettings(defaults: defaults), startsAutomatically: false,
                propertyPersistence: .init(fileURL: root.appendingPathComponent("values.json")),
                presentationPersistence: .init(fileURL: root.appendingPathComponent("presentation.json")),
                applicationRulesPersistence: .init(fileURL: root.appendingPathComponent("rules.json")),
                favoritesPersistence: .init(fileURL: root.appendingPathComponent("favorites.json")),
                hiddenPersistence: .init(fileURL: root.appendingPathComponent("hidden.json")),
                playlistPersistence: .init(fileURL: root.appendingPathComponent("playlists.json")),
                discoverInstalledLibraries: false, macOSWallpaperDiscoverer: { [] })
            let source = root.appendingPathComponent("12345")
            try writeJSON(["title": "Title", "type": "scene", "file": "scene.json"],
                          to: source.appendingPathComponent("project.json"))
            let json = Data(#"""
            {"general":{"orthogonalprojection":{"width":640,"height":360}},"objects":[{"text":"Title","id":1}]}
            """#.utf8)
            var package = Data([8, 0, 0, 0]) + Data("PKGV0023".utf8)
            package += [UInt32(1), 10].withUnsafeBytes { Data($0) }
            package += Data("scene.json".utf8)
            package += [UInt32(0), UInt32(json.count)].withUnsafeBytes { Data($0) }
            package += json
            try package.write(to: source.appendingPathComponent("scene.pkg"))
            let copy = try EditorSceneCopy(ProjectParser().parse(directoryURL: source))
            let editor = EditorSession()
            let packed = PackedSceneSession(copy: copy, store: store, editor: editor)
            editor.packed = packed
            try body(editor, packed)
        }
    }

    func testDroppedAssetUsesCanvasPositionAndUndoesInOneStep() throws {
        try withPackedSession { editor, packed in
            let source = try EditorSceneCopy(title: "Source", width: 320, height: 180, background: 0)
            let image = try EditorSceneAsset(url: XCTUnwrap(source.source.previewURL))
            let target = CGPoint(x: 25, y: 96)
            packed.insert(asset: image, origin: target)
            XCTAssertEqual(packed.selected?.origin, target)
            editor.undo.undo()
            XCTAssertEqual(packed.layers.count, 1)
            XCTAssertFalse(editor.dirty)
            packed.insert(asset: image, origin: CGPoint(x: -100, y: 10))
            XCTAssertEqual(packed.selected?.origin, CGPoint(x: 320, y: 180))
        }
    }

    func testPackedLockRejectsLayerEditsButAllowsNewDuplicates() throws {
        try withPackedSession { editor, packed in
            let original = try XCTUnwrap(packed.selected)
            packed.toggleLock(original.id)
            XCTAssertTrue(packed.selectionLocked)
            XCTAssertFalse(editor.canDeleteLayer)
            XCTAssertTrue(editor.canDuplicateLayer)
            XCTAssertFalse(editor.dirty)
            XCTAssertFalse(editor.undo.canUndo)
            editor.performLayerCommand(.duplicate)
            XCTAssertFalse(packed.selectionLocked)
            packed.selection = original.id
            let snapshot = packed.layers
            packed.binding(original, \.name).wrappedValue = "Changed"
            editor.performLayerCommand(.nudge(0, 10))
            editor.performLayerCommand(.delete)
            XCTAssertFalse(packed.canRemove)
            packed.reorder(from: IndexSet(integer: 1), to: 0)
            XCTAssertEqual(snapshot, packed.layers)
            packed.move(1)
            XCTAssertEqual(snapshot, packed.layers)
            packed.toggleLock(original.id)
            XCTAssertTrue(packed.canRemove)
            editor.performLayerCommand(.delete)
            XCTAssertEqual(packed.layers.count, 1)
        }
    }

    func testSceneOptionsShareLayerHistoryAndPublishToReopenableCopy() throws {
        try withPackedSession { editor, packed in
            var options = packed.options
            options[enabled: .parallax] = true
            options[.amount] = 1.4
            packed.changeOptions(options)
            XCTAssertEqual(packed.preview.options, options)
            XCTAssertTrue(editor.dirty)
            packed.insert()
            editor.undo.undo()
            XCTAssertEqual(packed.layers.count, 1)
            XCTAssertEqual(packed.options, options)
            editor.undo.undo()
            XCTAssertFalse(editor.dirty)
            XCTAssertEqual(packed.preview.options, packed.copy.scene.options)
            editor.undo.redo()
            try withTemporaryDirectory { directory in
                let result = try packed.copy.publish(packed.layers, title: "Scene",
                                                     into: directory.resolvingSymlinksInPath(), options: packed.options)
                XCTAssertEqual(try EditorSceneCopy(result).scene.options, options)
            }
        }
    }

    func testPackedPasteAndNudgeWithIsolatedStore() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try withPackedSession { editor, packed in
            @MainActor func run(_ command: EditorLayerCommand) { editor.performLayerCommand(command, pasteboard: board) }
            run(.copy)
            run(.paste)
            XCTAssertEqual(packed.layers.count, 2)
            XCTAssertNotEqual(packed.layers.first?.objectID, packed.selected?.objectID)
            let before = try XCTUnwrap(packed.selected?.origin)
            run(.nudge(0, 10))
            XCTAssertEqual(packed.selected?.origin?.y, before.y + 10)
            run(.undo)
            XCTAssertEqual(packed.selected?.origin, before)
            run(.undo)
            XCTAssertEqual(packed.layers.count, 1)
            run(.redo)
            XCTAssertEqual(packed.layers.count, 2)
            editor.closed()
            XCTAssertNil(editor.layerClipboard)
        }
    }

    func testPackedReorderUsesFrontToBackRowsAndSoloNeverEntersHistory() throws {
        try withPackedSession { editor, packed in
            packed.toggleSolo(0)
            XCTAssertFalse(editor.dirty)
            XCTAssertFalse(editor.undo.canUndo)
            XCTAssertEqual(packed.preview.soloID, 0)
            packed.toggleSolo(0)
            XCTAssertNil(packed.preview.soloID)
            packed.insert()
            packed.insert()
            packed.insert()
            let selection = try XCTUnwrap(packed.selection)
            packed.toggleSolo(selection)
            packed.reorder(from: IndexSet([0, 2]), to: 4)
            XCTAssertEqual(packed.layers.map(\.id), [1, 3, 0, 2])
            XCTAssertEqual(packed.selection, selection)
            editor.undo.undo()
            XCTAssertEqual(packed.layers.map(\.id), [0, 1, 2, 3])
            XCTAssertEqual(packed.soloID, selection)
            editor.undo.redo()
            XCTAssertEqual(packed.layers.map(\.id), [1, 3, 0, 2])
            packed.remove()
            XCTAssertNil(packed.soloID)
            XCTAssertNil(packed.preview.soloID)
        }
    }

    func testSoloPreviewOverridesVisibilityAndKeepsAncestorsEvenWithCycles() throws {
        let json = Data(#"""
        {"general":{"orthogonalprojection":{"width":640,"height":360}},"objects":[
            {"id":88,"empty":true,"visible":false,"parent":40},
            {"id":40,"empty":true,"parent":88},
            {"id":21,"text":"Title","visible":{"user":"active","value":false},"parent":40},
            {"id":99,"text":"Other","visible":{"user":"other","value":true},"parent":88}
        ]}
        """#.utf8)
        let layout = try EditorSceneLayout(json: json)
        var edits = Array(layout.layers.reversed())
        edits[1].text = "Edited"
        func rendered(_ soloID: Int?) throws -> [[String: Any]] {
            let data = try layout.applying(edits, to: json, soloID: soloID)
            let item = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(item["objects"] as? [[String: Any]])
        }
        let preview = try rendered(2)
        XCTAssertEqual(preview.compactMap { $0["visible"] as? Bool }, [false, true, true, true])
        XCTAssertEqual(preview[1]["text"] as? String, "Edited")
        let save = try rendered(nil)
        XCTAssertEqual((save[1]["visible"] as? [String: Any])?["user"] as? String, "active")
        XCTAssertEqual(save[3]["visible"] as? Bool, false)
        XCTAssertNil(save[2]["visible"])
    }
}
