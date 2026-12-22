import AppKit
import SwiftUI

enum WallpaperGridKeyboardAction: Equatable {
    case move(LibraryGridNavigationDirection)
    case apply
}

enum WallpaperGridKeyboardRouting {
    enum Scope {
        case grid
        case compact
    }

    @MainActor
    static func acceptsCompactNavigation(firstResponder: NSResponder?) -> Bool {
        // The inspector can contain a field editor, selectable text, sliders
        // and pickers that use the same keys for editing their own values.
        switch firstResponder {
        case is NSText, is NSTextField, is NSSlider, is NSStepper,
             is NSSegmentedControl, is NSPopUpButton, is NSColorWell, is NSTableView:
            return false
        default:
            return true
        }
    }

    static func selectionCommand(
        characters: String?, modifierFlags: NSEvent.ModifierFlags
    ) -> LibrarySelectionCommand? {
        guard modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return nil }
        switch characters?.lowercased() {
        case "a": return .selectAll
        case "d": return .deselectAll
        default: return nil
        }
    }

    static func action(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        isRepeat: Bool,
        scope: Scope = .grid
    ) -> WallpaperGridKeyboardAction? {
        let commandModifiers = modifierFlags.intersection([.command, .control, .option, .shift])
        guard commandModifiers.isEmpty else { return nil }

        switch keyCode {
        case 123:
            return .move(.left)
        case 124:
            return .move(.right)
        case 125 where scope == .grid:
            return .move(.down)
        case 126 where scope == .grid:
            return .move(.up)
        case 49 where scope == .grid && !isRepeat:
            return .apply
        default:
            return nil
        }
    }
}

/// SwiftUI's `onMoveCommand` is not consistently reached when the focused
/// selection surface is backed by an `NSScrollView`. Monitor the containing
/// window directly while the grid owns keyboard focus. Compact browsing also
/// handles held horizontal arrows when the inspector has no focused editor.
struct WallpaperGridKeyboardMonitor: NSViewRepresentable {
    let isActive: Bool
    var scope: WallpaperGridKeyboardRouting.Scope = .grid
    let move: (LibraryGridNavigationDirection) -> Void
    let apply: (() -> Void)?
    var changeSelection: ((LibrarySelectionCommand) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(isActive: isActive, scope: scope, move: move, apply: apply, changeSelection: changeSelection)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.monitoredView = view
        context.coordinator.installMonitor()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.scope = scope
        context.coordinator.move = move
        context.coordinator.apply = apply
        context.coordinator.changeSelection = changeSelection
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    @MainActor
    final class Coordinator {
        weak var monitoredView: NSView?
        var isActive: Bool
        var scope: WallpaperGridKeyboardRouting.Scope
        var move: (LibraryGridNavigationDirection) -> Void
        var apply: (() -> Void)?
        var changeSelection: ((LibrarySelectionCommand) -> Void)?
        private var eventMonitor: Any?

        init(
            isActive: Bool,
            scope: WallpaperGridKeyboardRouting.Scope,
            move: @escaping (LibraryGridNavigationDirection) -> Void,
            apply: (() -> Void)?,
            changeSelection: ((LibrarySelectionCommand) -> Void)?
        ) {
            self.isActive = isActive
            self.scope = scope
            self.move = move
            self.apply = apply
            self.changeSelection = changeSelection
        }

        func installMonitor() {
            removeMonitor()
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
                [weak self] event in
                let handled = MainActor.assumeIsolated {
                    self?.handle(event) ?? false
                }
                return handled ? nil : event
            }
        }

        func removeMonitor() {
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let monitoredView, !monitoredView.isHiddenOrHasHiddenAncestor,
                  let window = monitoredView.window, event.window === window else { return false }

            // A sidebar filter can take focus without changing the selection target.
            // Field editors and sheets keep their own Command shortcuts.
            if scope == .grid, let changeSelection, event.modifierFlags.contains(.command),
               let command = WallpaperGridKeyboardRouting.selectionCommand(
                   characters: event.charactersIgnoringModifiers, modifierFlags: event.modifierFlags
               ) {
                guard window.isKeyWindow, window.attachedSheet == nil,
                      !(window.firstResponder is NSText), !(window.firstResponder is NSTextField)
                else { return false }
                if !event.isARepeat { changeSelection(command) }
                return true
            }

            guard isActive,
                  let action = WallpaperGridKeyboardRouting.action(
                    keyCode: event.keyCode,
                    modifierFlags: event.modifierFlags,
                    isRepeat: event.isARepeat,
                    scope: scope
                  )
            else { return false }

            if scope == .compact {
                guard window.isKeyWindow, window.attachedSheet == nil,
                      WallpaperGridKeyboardRouting.acceptsCompactNavigation(firstResponder: window.firstResponder)
                else { return false }
            }

            switch action {
            case .move(let direction):
                move(direction)
                return true
            case .apply:
                guard let apply else { return false }
                apply()
                return true
            }
        }
    }
}
