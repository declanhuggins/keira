import AppKit
import SwiftUI

@MainActor @Observable
final class EditorCommandFocus {
    static let shared = EditorCommandFocus()
    weak var session: EditorSession?
}

@MainActor
final class WallpaperEditorWindowController: NSObject, NSWindowDelegate {
    static let shared = WallpaperEditorWindowController()
    private var window: NSWindow?
    private var session: EditorSession?
    private var keyboardMonitor: Any?

    func show(store: WallpaperStore, editing project: WallpaperProject? = nil) {
        prepare(store: store, editing: project) { [weak self] state in
            self?.present(state)
        }
    }

    func prepare(store: WallpaperStore, editing project: WallpaperProject?, ready: @escaping (EditorSession) -> Void) {
        // Reserve the session during import, but never mount the example or
        // bring the previous document forward while the copy is loading.
        if session?.busy == true { return }
        let state = session ?? EditorSession()
        session = state
        state.library = store
        state.onExport = { directory in
            store.settings.addLibraryRoot(directory)
            store.refresh()
        }
        guard let project else { return ready(state) }
        state.editCopy(project) { [weak self] opened in
            guard let self, self.session === state else { return }
            if opened {
                ready(state)
            } else if self.window == nil {
                self.session = nil
            }
        }
    }

    private func present(_ state: EditorSession) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1180, height: 750),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered, defer: false
            )
            window.acceptsMouseMovedEvents = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentMinSize = NSSize(width: 920, height: 530)
            window.center()
            window.setFrameAutosaveName("KeiraWallpaperEditor")
            // Give the split view its restored width on the first layout pass.
            let host = NSHostingController(rootView: WallpaperEditorView(session: state))
            host.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
            window.contentViewController = host
            self.window = window
            state.window = window
            state.updateWindow()
            keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.route(event) == true }
                return handled ? nil : event
            }
        }
        window?.contentView?.layoutSubtreeIfNeeded()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func route(_ event: NSEvent) -> Bool {
        guard let window, let session, session.web == nil, event.window === window, window.isKeyWindow,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              let command = EditorLayerCommand(event, responder: window.firstResponder) else { return false }
        // Do not fall through to the application's undo manager during a save.
        if !event.isARepeat || command.repeats { session.performLayerCommand(command) }
        return true
    }

    func canCloseForTermination() -> Bool {
        session?.confirmReplacement() ?? true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { canCloseForTermination() }

    func windowDidBecomeKey(_ notification: Notification) {
        EditorCommandFocus.shared.session = session
    }

    func windowDidResignKey(_ notification: Notification) {
        EditorCommandFocus.shared.session = nil
    }

    func windowWillClose(_ notification: Notification) {
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        keyboardMonitor = nil
        session?.closed()
        session = nil
        window = nil
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { session?.undo }
}
