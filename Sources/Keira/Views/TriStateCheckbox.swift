import AppKit
import SwiftUI

/// One native include/exclude row used by both filter surfaces. A single click
/// cycles Any -> Include -> Exclude -> Any; the AppKit mixed state is reserved
/// for the excluded leaf state.
struct SidebarTriStateFilterRow: View {
  let title: String
  let state: SidebarFilterSelectionState
  let onChange: (SidebarFilterSelectionState) -> Void

  var body: some View {
    TriStateCheckbox(
      title: title,
      state: nativeState,
      controlSize: .regular
    ) {
      onChange(state.next)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .help("\(title): \(state.title). Click for \(state.next.title.lowercased()).")
    .accessibilityLabel(title)
    .accessibilityValue(state.title)
    .accessibilityHint("Cycles between include, exclude, and no filter")
  }

  private var nativeState: NSControl.StateValue {
    switch state {
    case .any: .off
    case .included: .on
    case .excluded: .mixed
    }
  }
}

/// A narrow AppKit bridge for the native mixed-state checkbox that SwiftUI's
/// macOS `Toggle` does not expose.
struct TriStateCheckbox: NSViewRepresentable {
  let title: String
  let state: NSControl.StateValue
  let controlSize: NSControl.ControlSize
  let onToggle: () -> Void

  init(
    title: String,
    state: LibraryResolutionGroupSelectionState,
    controlSize: NSControl.ControlSize,
    onToggle: @escaping () -> Void
  ) {
    let nativeState: NSControl.StateValue
    switch state {
    case .off: nativeState = .off
    case .mixed: nativeState = .mixed
    case .on: nativeState = .on
    }
    self.init(
      title: title,
      state: nativeState,
      controlSize: controlSize,
      onToggle: onToggle
    )
  }

  init(
    title: String,
    state: NSControl.StateValue,
    controlSize: NSControl.ControlSize,
    onToggle: @escaping () -> Void
  ) {
    self.title = title
    self.state = state
    self.controlSize = controlSize
    self.onToggle = onToggle
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(onToggle: onToggle)
  }

  func makeNSView(context: Context) -> NSButton {
    let button = NSButton(
      checkboxWithTitle: title,
      target: context.coordinator,
      action: #selector(Coordinator.toggle)
    )
    button.allowsMixedState = true
    button.controlSize = controlSize
    button.font = titleFont(for: controlSize)
    button.cell?.lineBreakMode = .byTruncatingTail
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return button
  }

  func updateNSView(_ button: NSButton, context: Context) {
    context.coordinator.onToggle = onToggle
    button.title = title
    button.controlSize = controlSize
    button.font = titleFont(for: controlSize)
    button.state = state
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    nsView button: NSButton,
    context: Context
  ) -> CGSize? {
    let intrinsicSize = button.intrinsicContentSize
    guard let proposedWidth = proposal.width, proposedWidth.isFinite else {
      return intrinsicSize
    }

    // A vertical ScrollView centers content that becomes wider than its
    // viewport. Long resolution labels previously let this AppKit control's
    // intrinsic width widen the whole filter stack, clipping both edges of the
    // sidebar. Accept the finite SwiftUI proposal and truncate only the label.
    return CGSize(width: max(0, proposedWidth), height: intrinsicSize.height)
  }

  private func titleFont(for controlSize: NSControl.ControlSize) -> NSFont {
    let pointSize: CGFloat =
      switch controlSize {
      case .mini: 9
      case .small: 11
      case .regular, .large, .extraLarge: 12
      @unknown default: 12
      }
    return NSFont.systemFont(ofSize: pointSize)
  }

  @MainActor
  final class Coordinator: NSObject {
    var onToggle: () -> Void

    init(onToggle: @escaping () -> Void) {
      self.onToggle = onToggle
    }

    @objc func toggle() {
      onToggle()
    }
  }
}
