import AppKit
import SwiftUI

/// Select on the first mouse-up. Competing single- and double-tap gestures
/// would make selection wait for the system double-click interval.
struct WallpaperSelectionButton<Label: View>: View {
  let select: () -> Void
  let apply: () -> Void
  @ViewBuilder let label: () -> Label

  var body: some View {
    Button {
      // A per-tile TapGesture can count two visits to the same tile as a
      // double-click even when other tiles were clicked in between.
      if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2 {
        apply()
      } else {
        select()
      }
    } label: {
      label()
    }
  }
}

extension View {
  func wallpaperContextMenu<Actions: View>(
    @ViewBuilder actions: @escaping () -> Actions
  ) -> some View {
    modifier(WallpaperContextMenu(actions: actions))
  }
}

private struct WallpaperContextMenu<Actions: View>: ViewModifier {
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
  let actions: () -> Actions

  func body(content: Content) -> some View {
    if #available(macOS 14.4, *), !voiceOverEnabled {
      content.overlay { WallpaperMenuSurface(actions: actions) }
    } else {
      // Keep SwiftUI's accessibility path for opening the context menu.
      content.contextMenu(menuItems: actions)
    }
  }
}

/// SwiftUI can eagerly rebuild a context menu for every visible card on
/// selection. Defer file validation and collection lookups to secondary click.
@available(macOS 14.4, *)
private struct WallpaperMenuSurface<Actions: View>: NSViewRepresentable {
  let actions: () -> Actions

  func makeNSView(context: Context) -> MenuView {
    let view = MenuView()
    view.setAccessibilityElement(false)
    return view
  }

  func updateNSView(_ view: MenuView, context: Context) {
    view.actions = actions
  }

  final class MenuView: NSView {
    var actions: (() -> Actions)?

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent,
            event.type == .rightMouseDown ||
              (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
      else { return nil }
      return super.hitTest(point)
    }

    override func rightMouseDown(with event: NSEvent) {
      guard let actions else { return }
      NSMenu.popUpContextMenu(NSHostingMenu(rootView: actions()), with: event, for: self)
    }

    override func mouseDown(with event: NSEvent) {
      if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
      else { super.mouseDown(with: event) }
    }
  }
}
