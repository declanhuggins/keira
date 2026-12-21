import AppKit
import SwiftUI

/// Leave selection and keyboard navigation with List, replacing only
/// AppKit's emphasized accent fill in the two source lists.
struct SidebarSelectionStyle: NSViewRepresentable {
  func makeNSView(context: Context) -> Installer { Installer() }
  func updateNSView(_ view: Installer, context: Context) { view.install() }

  final class Installer: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      install()
    }

    func install() {
      var ancestor = superview
      while let view = ancestor {
        if let table = view as? NSTableView {
          if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
          return
        }
        ancestor = view.superview
      }
    }
  }
}

extension View {
  func sidebarSelection(_ selected: Bool) -> some View {
    background {
      if selected { SidebarSelectionStyle().frame(width: 0, height: 0) }
    }
    .listRowBackground(
      Group {
        if selected {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.gray.opacity(0.28))
            .padding(.horizontal, 10)
            .sidebarRowEdgeEffect()
        }
      }
    )
  }
}
