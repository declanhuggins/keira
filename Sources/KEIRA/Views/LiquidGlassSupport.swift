import AppKit
import SwiftUI

extension View {
  /// Applies the native interactive glass surface where the OS supports it,
  /// with an adaptive material fallback on earlier supported macOS releases.
  func keiraGlassSurface(
    cornerRadius: CGFloat,
    interactive: Bool = false
  ) -> some View {
    modifier(
      KEIRAGlassSurfaceModifier(
        cornerRadius: cornerRadius,
        interactive: interactive
      )
    )
  }

  func keiraGlassButtonStyle(
    fallbackStyle: KEIRAFallbackButtonStyle = .bordered
  ) -> some View {
    modifier(
      KEIRAGlassButtonModifier(
        fallbackStyle: fallbackStyle,
        prominence: .standard
      )
    )
  }

  func keiraProminentGlassButtonStyle(
    fallbackStyle: KEIRAFallbackButtonStyle = .borderedProminent
  ) -> some View {
    modifier(
      KEIRAGlassButtonModifier(
        fallbackStyle: fallbackStyle,
        prominence: .prominent
      )
    )
  }

  /// Uses the custom toolbar fallback required by the current macOS 27 beta.
  /// The system's shared toolbar surface is not emitted for Keira's split-view
  /// hierarchy, while `GlassButtonStyle` creates an undersized nested platter.
  func keiraCircularToolbarButtonStyle(
    fallbackStyle: KEIRAFallbackButtonStyle = .bordered
  ) -> some View {
    modifier(KEIRACircularToolbarButtonModifier(fallbackStyle: fallbackStyle))
  }
}

/// Finder-style sidebar translucency must sample pixels behind the window.
/// SwiftUI's `Material` samples only the current window hierarchy here, so use
/// AppKit's semantic sidebar material and behind-window compositor directly.
struct KEIRASidebarMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    Self.makeEffectView()
  }

  func updateNSView(_ effectView: NSVisualEffectView, context: Context) {
    Self.configure(effectView)
  }

  static func makeEffectView() -> NSVisualEffectView {
    let effectView = NSVisualEffectView()
    configure(effectView)
    return effectView
  }

  private static func configure(_ effectView: NSVisualEffectView) {
    effectView.material = .sidebar
    effectView.blendingMode = .behindWindow
    effectView.state = .followsWindowActiveState
    effectView.isEmphasized = false
    effectView.setAccessibilityElement(false)
  }
}

/// Blur scrolled artwork across sibling hosting views inside this window.
/// The split controller owns the exact clip and tracks both pane dividers.
struct KEIRAToolbarMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let effect = NSVisualEffectView()
    effect.material = .headerView
    effect.blendingMode = .withinWindow
    effect.state = .active
    effect.setAccessibilityElement(false)
    return effect
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Nearby custom glass views share one renderer, as recommended by Apple.
/// The container also provides the geometry context for fluid interactions.
struct KEIRAGlassEffectGroup<Content: View>: View {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  let spacing: CGFloat?
  private let content: Content

  init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
    self.spacing = spacing
    self.content = content()
  }

  @ViewBuilder
  var body: some View {
    if !reduceTransparency,
      #available(macOS 26.0, *)
    {
      GlassEffectContainer(spacing: spacing) {
        content
      }
    } else {
      content
    }
  }
}

enum KEIRAFallbackButtonStyle {
  case automatic
  case bordered
  case borderedProminent
  case borderless
  case plain
}

private enum KEIRAGlassButtonProminence {
  case standard
  case prominent
}

// Accessory labels live outside NSToolbar's automatic inactive tint.
struct TitlebarSymbolActivity: ViewModifier {
  @Environment(\.appearsActive) private var appearsActive

  func body(content: Content) -> some View {
    content.opacity(appearsActive ? 1 : 0.28)
  }
}

enum KEIRAToolbarInteractionVisuals {
  static let pressedScale: CGFloat = 0.97

  static func scale(
    isHovered: Bool,
    isPressed: Bool,
    isEnabled: Bool,
    reduceMotion: Bool
  ) -> CGFloat {
    guard isEnabled, !reduceMotion else { return 1 }
    if isPressed { return pressedScale }
    return 1
  }

  static func highlightOpacity(isHovered: Bool, isEnabled: Bool) -> Double {
    isEnabled && isHovered ? 0.13 : 0
  }
}

extension View {
  func controlHoverHighlight<S: Shape>(in shape: S) -> some View {
    modifier(ControlHoverHighlight(shape: shape))
  }
}

/// Tint only the control under the pointer. Keep the native press, focus and
/// menu behavior, and never change the label's size or position on hover.
private struct ControlHoverHighlight<S: Shape>: ViewModifier {
  let shape: S
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  func body(content: Content) -> some View {
    content
      .overlay {
        shape
          .fill(.primary.opacity(KEIRAToolbarInteractionVisuals.highlightOpacity(
            isHovered: hovered, isEnabled: isEnabled)))
          .allowsHitTesting(false)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
      }
      .onHover { hovered = $0 }
      .onDisappear { hovered = false }
  }
}

@available(macOS 26.0, *)
private struct KEIRAToolbarGlassButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    KEIRAToolbarGlassButtonBody(
      configuration: configuration,
      isEnabled: isEnabled
    )
  }
}

@available(macOS 26.0, *)
private struct KEIRAToolbarGlassButtonBody: View {
  @Environment(\.sharesToolbarGlass) private var sharesToolbarGlass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  let configuration: ButtonStyle.Configuration
  let isEnabled: Bool

  private var label: some View {
    configuration.label
      .modifier(TitlebarSymbolActivity())
      .frame(
        width: LibraryShellMetrics.unifiedToolbarControlDiameter,
        height: LibraryShellMetrics.unifiedToolbarControlDiameter
      )
      .contentShape(Rectangle())
  }

  var body: some View {
    Group {
      if sharesToolbarGlass {
        // One stationary glass group, with a separate inset target for each
        // action. Keep the whole pitch clickable, including the vertical inset.
        label.background {
          Capsule()
            .fill(.primary.opacity(configuration.isPressed && isEnabled ? 0.22 :
              KEIRAToolbarInteractionVisuals.highlightOpacity(
                isHovered: isHovered, isEnabled: isEnabled)))
            .padding(.vertical, 4)
            .allowsHitTesting(false)
        }
      } else {
        label.glassEffect(.regular.interactive(isEnabled), in: Circle())
      }
    }
      .scaleEffect(
        KEIRAToolbarInteractionVisuals.scale(
          isHovered: isHovered,
          isPressed: configuration.isPressed,
          isEnabled: isEnabled,
          reduceMotion: reduceMotion
        )
      )
      .opacity(isEnabled ? 1 : 0.42)
      .animation(
        reduceMotion ? nil : .easeOut(duration: 0.13),
        value: isHovered
      )
      .animation(
        reduceMotion ? nil : .easeOut(duration: 0.08),
        value: configuration.isPressed
      )
      .onHover { isHovered = $0 }
  }
}

private struct KEIRACircularToolbarButtonModifier: ViewModifier {
  let fallbackStyle: KEIRAFallbackButtonStyle

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *) {
      content
        .buttonStyle(KEIRAToolbarGlassButtonStyle())
        .imageScale(.large)
        .symbolRenderingMode(.hierarchical)
    } else {
      content
        .keiraGlassButtonStyle(fallbackStyle: fallbackStyle)
        .buttonBorderShape(.circle)
    }
  }
}

private struct KEIRAGlassButtonModifier: ViewModifier {
  let fallbackStyle: KEIRAFallbackButtonStyle
  let prominence: KEIRAGlassButtonProminence

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *) {
      switch prominence {
      case .standard:
        content.buttonStyle(.glass(.regular.interactive()))
      case .prominent:
        content.buttonStyle(.glassProminent)
      }
    } else {
      switch fallbackStyle {
      case .automatic:
        content.buttonStyle(.automatic)
      case .bordered:
        content.buttonStyle(.bordered)
      case .borderedProminent:
        content.buttonStyle(.borderedProminent)
      case .borderless:
        content.buttonStyle(.borderless)
      case .plain:
        content.buttonStyle(.plain)
      }
    }
  }
}

private struct KEIRAGlassSurfaceModifier: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  let cornerRadius: CGFloat
  let interactive: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

    if reduceTransparency {
      content.background(Color(nsColor: .controlBackgroundColor), in: shape)
    } else if #available(macOS 26.0, *) {
      content.glassEffect(.regular.interactive(interactive), in: shape)
    } else {
      content.background(.regularMaterial, in: shape)
    }
  }
}

/// A small AppKit bridge used by the in-content library header on older
/// presentation paths. The macOS 26 window toolbar uses SwiftUI `searchable`
/// so the system owns the complete Finder-style toolbar search treatment.
struct KEIRANativeSearchField: NSViewRepresentable {
  @Binding var text: String
  var placeholder = "Search wallpapers"
  var controlSize: NSControl.ControlSize = .small

  func makeCoordinator() -> Coordinator {
    Coordinator(text: $text)
  }

  func makeNSView(context: Context) -> NSSearchField {
    let searchField = NSSearchField()
    searchField.placeholderString = placeholder
    searchField.controlSize = controlSize
    searchField.sendsSearchStringImmediately = true
    searchField.sendsWholeSearchString = false
    searchField.target = context.coordinator
    searchField.action = #selector(Coordinator.searchChanged(_:))
    return searchField
  }

  func updateNSView(_ searchField: NSSearchField, context: Context) {
    if searchField.stringValue != text {
      searchField.stringValue = text
    }
    if searchField.placeholderString != placeholder {
      searchField.placeholderString = placeholder
    }
    if searchField.controlSize != controlSize {
      searchField.controlSize = controlSize
    }
    context.coordinator.text = $text
  }

  @MainActor
  final class Coordinator: NSObject {
    var text: Binding<String>

    init(text: Binding<String>) {
      self.text = text
    }

    @objc func searchChanged(_ sender: NSSearchField) {
      text.wrappedValue = sender.stringValue
    }
  }
}

enum ToolbarSearchMotion {
  // Interactive glass swells beyond the hit region during a press.
  static let pressInset: CGFloat = 6

  static func accessoryWidth(for width: CGFloat) -> CGFloat {
    width + LibraryShellMetrics.unifiedToolbarTrailingInset
  }

  static let duration: TimeInterval = 0.22

  static func width(_ progress: CGFloat) -> CGFloat {
    let diameter = LibraryShellMetrics.unifiedToolbarControlDiameter
    return diameter + (LibraryShellMetrics.modernTitlebarExpandedSearchWidth - diameter) * progress
  }

  static func progress(width: CGFloat) -> CGFloat {
    let diameter = LibraryShellMetrics.unifiedToolbarControlDiameter
    return min(1, max(0, (width - diameter) /
      (LibraryShellMetrics.modernTitlebarExpandedSearchWidth - diameter)))
  }
}

@available(macOS 26.0, *)
struct KEIRAToolbarSearch: View {
  @Environment(\.appearsActive) private var appearsActive
  @Binding var text: String
  @Binding var expanded: Bool
  let prompt: String
  private let diameter = LibraryShellMetrics.unifiedToolbarControlDiameter

  var body: some View {
    GeometryReader { proxy in
      control(progress: ToolbarSearchMotion.progress(width: proxy.size.width))
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .trailing)
    }
  }

  private func control(progress: CGFloat) -> some View {
    let fieldOpacity = min(1, max(0, (progress - 0.24) / 0.42))
    let iconOpacity = max(0, 1 - progress * 1.4)
    // Keep the editor mounted and let the clip follow the actual host.
    return Color.clear
      .frame(width: ToolbarSearchMotion.width(progress), height: diameter)
      .overlay(alignment: .leading) {
        HStack(spacing: 0) {
          Image(systemName: "magnifyingglass")
            .modifier(TitlebarSymbolActivity())
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(width: diameter)
            .accessibilityHidden(true)
          KEIRAToolbarSearchTextField(
            text: $text, placeholder: prompt, requestsFocus: expanded,
            onCancel: { text = ""; expanded = false }
          )
          .frame(maxWidth: .infinity, minHeight: 22)
          if !text.isEmpty {
            Button { text = "" } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                .modifier(TitlebarSymbolActivity())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear Search")
          }
        }
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity)
        .opacity(fieldOpacity)
        .allowsHitTesting(expanded)
        .accessibilityHidden(!expanded)
      }
      .overlay(alignment: .trailing) {
        Button { expanded = true } label: {
          Image(systemName: "magnifyingglass")
            .modifier(TitlebarSymbolActivity())
            .font(.system(size: 17))
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .scaleEffect(0.48 + 0.52 * iconOpacity)
        .opacity(iconOpacity)
        .allowsHitTesting(!expanded)
        .accessibilityHidden(expanded)
        .accessibilityLabel(prompt)
        .help("\(prompt) (Command-F)")
      }
      .clipShape(Capsule())
      .glassEffect(.regular.interactive(!expanded), in: Capsule())
      .overlay {
        Capsule().strokeBorder(Color.accentColor, lineWidth: 3)
          .opacity(expanded && appearsActive ? max(0, (progress - 0.7) / 0.3) : 0)
          .allowsHitTesting(false)
      }
  }
}

/// The modern toolbar owns its icon, capsule, focus ring, and Liquid Glass in
/// SwiftUI. This bridge supplies only the editable text and reliable AppKit
/// first-responder behavior required inside an `NSToolbar` host.
struct KEIRAToolbarSearchTextField: NSViewRepresentable {
  @Binding var text: String
  var placeholder = "Search"
  var requestsFocus = false
  var onCancel: () -> Void = {}

  func makeCoordinator() -> Coordinator {
    Coordinator(text: $text, onCancel: onCancel)
  }

  func makeNSView(context: Context) -> NSTextField {
    let textField = NSTextField()
    textField.placeholderString = placeholder
    textField.isBezeled = false
    textField.drawsBackground = false
    textField.focusRingType = .none
    textField.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    textField.maximumNumberOfLines = 1
    textField.lineBreakMode = .byTruncatingTail
    textField.delegate = context.coordinator
    return textField
  }

  func updateNSView(_ textField: NSTextField, context: Context) {
    if textField.stringValue != text {
      textField.stringValue = text
    }
    if textField.placeholderString != placeholder {
      textField.placeholderString = placeholder
    }

    if textField.isEnabled != requestsFocus { textField.isEnabled = requestsFocus }
    context.coordinator.text = $text
    context.coordinator.onCancel = onCancel

    if requestsFocus, !context.coordinator.didRequestFocus {
      context.coordinator.didRequestFocus = true
      DispatchQueue.main.async { [weak textField, weak coordinator = context.coordinator] in
        guard let textField, let coordinator, textField.isEnabled else { return }
        guard let window = textField.window else {
          coordinator.didRequestFocus = false
          return
        }
        coordinator.didRequestFocus = window.makeFirstResponder(textField)
      }
    } else if !requestsFocus {
      context.coordinator.didRequestFocus = false
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var text: Binding<String>
    var onCancel: () -> Void
    var didRequestFocus = false

    init(text: Binding<String>, onCancel: @escaping () -> Void) {
      self.text = text
      self.onCancel = onCancel
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let textField = notification.object as? NSTextField else { return }
      text.wrappedValue = textField.stringValue
    }

    func control(
      _ control: NSControl,
      textView: NSTextView,
      doCommandBy commandSelector: Selector
    ) -> Bool {
      guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
        return false
      }

      text.wrappedValue = ""
      onCancel()
      control.window?.makeFirstResponder(nil)
      return true
    }
  }
}


extension EnvironmentValues {
  @Entry var sharesToolbarGlass = false
}
