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
      KeiraGlassSurfaceModifier(
        cornerRadius: cornerRadius,
        interactive: interactive
      )
    )
  }

  func keiraGlassButtonStyle(
    fallbackStyle: KeiraFallbackButtonStyle = .bordered
  ) -> some View {
    modifier(
      KeiraGlassButtonModifier(
        fallbackStyle: fallbackStyle,
        prominence: .standard
      )
    )
  }

  func keiraProminentGlassButtonStyle(
    fallbackStyle: KeiraFallbackButtonStyle = .borderedProminent
  ) -> some View {
    modifier(
      KeiraGlassButtonModifier(
        fallbackStyle: fallbackStyle,
        prominence: .prominent
      )
    )
  }

  /// Uses the custom toolbar fallback required by the current macOS 27 beta.
  /// The system's shared toolbar surface is not emitted for Keira's split-view
  /// hierarchy, while `GlassButtonStyle` creates an undersized nested platter.
  func keiraCircularToolbarButtonStyle(
    fallbackStyle: KeiraFallbackButtonStyle = .bordered
  ) -> some View {
    modifier(KeiraCircularToolbarButtonModifier(fallbackStyle: fallbackStyle))
  }
}

/// Finder-style sidebar translucency must sample pixels behind the window.
/// SwiftUI's `Material` samples only the current window hierarchy here, so use
/// AppKit's semantic sidebar material and behind-window compositor directly.
struct KeiraSidebarMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> SidebarSurface { SidebarSurface() }
  func updateNSView(_ view: SidebarSurface, context: Context) {}

  // The full-screen toolbar and source list occupy different windows.
  // Give their native blur the same neutral source instead of sampling
  // the desktop twice through separate behind-window materials.
  final class SidebarSurface: NSView {
    private let effect = KeiraSidebarMaterial.makeEffectView()
    private let toolbar: Bool
    private(set) var neutral = false

    init(toolbar: Bool = false) {
      self.toolbar = toolbar
      super.init(frame: .zero)
      // AppKit may invalidate the entire titlebar when it reveals the
      // traffic lights. Never paint over neighboring toolbar items.
      clipsToBounds = true
      effect.autoresizingMask = [.width, .height]
      addSubview(effect)
      setAccessibilityElement(false)
      refreshMaterial()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self)
      if let window, !toolbar {
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
          center.addObserver(self, selector: #selector(changeMode(_:)), name: name, object: window)
        }
      }
      refreshMaterial()
    }

    @objc private func changeMode(_ note: Notification) {
      applyNeutral(note.name == NSWindow.willEnterFullScreenNotification)
    }

    private func refreshMaterial() {
      applyNeutral(toolbar || window?.styleMask.contains(.fullScreen) == true)
    }

    private func applyNeutral(_ enabled: Bool) {
      guard neutral != enabled else { return }
      neutral = enabled
      effect.blendingMode = enabled ? .withinWindow : .behindWindow
      effect.material = enabled ? .headerView : .sidebar
      needsDisplay = true
    }

    override func draw(_ dirtyRect: CGRect) {
      guard neutral else { return }
      let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      NSColor(white: dark ? 0.21 : 0.94, alpha: 1).setFill()
      bounds.intersection(dirtyRect).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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

extension View {
  func toolbarBottomSeparator() -> some View {
    overlay(alignment: .bottom) {
      Rectangle().fill(.separator.opacity(0.55)).frame(height: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

/// Native material for compact mode and the accessible split-view fallback.
struct KeiraToolbarMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    Self.makeEffectView()
  }

  static func makeEffectView() -> NSVisualEffectView {
    let effect = NSVisualEffectView()
    effect.material = .popover
    effect.blendingMode = .withinWindow
    effect.state = .active
    effect.setAccessibilityElement(false)
    return effect
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Nearby custom glass views share one renderer, as recommended by Apple.
/// The container also provides the geometry context for fluid interactions.
struct KeiraGlassEffectGroup<Content: View>: View {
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

enum KeiraFallbackButtonStyle {
  case automatic
  case bordered
  case borderedProminent
  case borderless
  case plain
}

private enum KeiraGlassButtonProminence {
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

// AppKit supplies the grouped press effect. Supplement its faint hover tint
// without changing toolbar item widths, native button actions or spacing.
struct GroupedToolbarHighlight: ViewModifier {
  var active = true
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  @ViewBuilder
  func body(content: Content) -> some View {
    if active, #available(macOS 26.0, *) {
      content
        .contentShape(Rectangle().inset(by: -5))
        .background {
          Capsule()
            .fill(colorScheme == .dark ? Color.white : Color.black)
            .opacity(enabled && hovered ? 0.06 : 0)
            .frame(width: 32, height: 29)
            .allowsHitTesting(false)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: hovered)
        }
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
    } else {
      content
    }
  }
}

enum KeiraToolbarInteractionVisuals {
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

// Accessory hosts don't inherit NSToolbar's hover and press treatment.
// Keep the hit area fixed and animate only the glass and its symbol.
@available(macOS 26.0, *)
struct TitlebarAccessoryButtonStyle: ButtonStyle {
  var interactive = true
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var enabled
  @Environment(\.appearsActive) private var active
  @State private var hovered = false

  static func pressScale(pressed: Bool, reduceMotion: Bool) -> CGFloat {
    pressed && !reduceMotion ? 1.065 : 1
  }

  func makeBody(configuration: Configuration) -> some View {
    let pressed = interactive && enabled && configuration.isPressed
    let highlighted = interactive && enabled && active && hovered && !pressed
    configuration.label
      .foregroundStyle(.primary.opacity(pressed ? 1 : 0.95))
      .background {
        let hoverTint = colorScheme == .dark ? Color.white.opacity(0.105) : Color.black.opacity(0.06)
        Capsule().fill(pressed ? Color.black.opacity(0.11) : highlighted ? hoverTint : .clear)
      }
      .glassEffect(.regular, in: Capsule())
      .scaleEffect(Self.pressScale(pressed: pressed, reduceMotion: reduceMotion))
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
      .animation(reduceMotion ? nil : .snappy(duration: 0.18, extraBounce: 0), value: pressed)
      .onHover { hovered = $0 }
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
          .fill(.primary.opacity(KeiraToolbarInteractionVisuals.highlightOpacity(
            isHovered: hovered, isEnabled: isEnabled)))
          .allowsHitTesting(false)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
      }
      .onHover { hovered = $0 }
      .onDisappear { hovered = false }
  }
}

@available(macOS 26.0, *)
private struct KeiraToolbarGlassButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    KeiraToolbarGlassButtonBody(
      configuration: configuration,
      isEnabled: isEnabled
    )
  }
}

@available(macOS 26.0, *)
private struct KeiraToolbarGlassButtonBody: View {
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
              KeiraToolbarInteractionVisuals.highlightOpacity(
                isHovered: isHovered, isEnabled: isEnabled)))
            .padding(.vertical, 4)
            .allowsHitTesting(false)
        }
      } else {
        label.glassEffect(.regular.interactive(isEnabled), in: Circle())
      }
    }
      .scaleEffect(
        KeiraToolbarInteractionVisuals.scale(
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

private struct KeiraCircularToolbarButtonModifier: ViewModifier {
  let fallbackStyle: KeiraFallbackButtonStyle

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *) {
      content
        .buttonStyle(KeiraToolbarGlassButtonStyle())
        .imageScale(.large)
        .symbolRenderingMode(.hierarchical)
    } else {
      content
        .keiraGlassButtonStyle(fallbackStyle: fallbackStyle)
        .buttonBorderShape(.circle)
    }
  }
}

private struct KeiraGlassButtonModifier: ViewModifier {
  let fallbackStyle: KeiraFallbackButtonStyle
  let prominence: KeiraGlassButtonProminence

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

private struct KeiraGlassSurfaceModifier: ViewModifier {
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
struct KeiraNativeSearchField: NSViewRepresentable {
  @Binding var text: String
  var placeholder = "Search wallpapers"
  var controlSize: NSControl.ControlSize = .small

  func makeCoordinator() -> Coordinator {
    Coordinator(text: $text)
  }

  static func focus(_ field: NSSearchField) -> Bool {
    guard field.isEnabled, let window = field.window else { return false }
    // Moving between fullscreen and the regular titlebar can leave a stale
    // key loop. AutoFill walks it on focus, even for NSSearchField. Rebuild
    // once when opening the editor, never on keystrokes or animation ticks.
    window.recalculateKeyViewLoop()
    return window.makeFirstResponder(field)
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

// Only the search accessory and title observe display ticks, never the grid.
@Observable
final class ToolbarSearchGeometry {
  var width = LibraryShellMetrics.unifiedToolbarControlDiameter
  var expandedWidth = LibraryShellMetrics.modernTitlebarExpandedSearchWidth
}

enum ToolbarSearchMotion {
  // Interactive glass swells beyond the hit region during a press.
  static let pressInset: CGFloat = 6

  static let focusRingWidth: CGFloat = 3.5

  static func accessoryWidth(for width: CGFloat) -> CGFloat {
    width + LibraryShellMetrics.unifiedToolbarTrailingInset + pressInset - leadingOverflow(for: width)
  }

  // Either titlebar can clip at the accessory boundary, even with an
  // unclipped host. Borrow the gap only for the resting button's press.
  // Bring the full inset inside the accessory before the editor appears.
  static func leadingOverflow(for width: CGFloat) -> CGFloat {
    let travel = max(0, width - LibraryShellMetrics.unifiedToolbarControlDiameter)
    return max(0, pressInset - travel / 3)
  }

  static let duration: TimeInterval = 0.16

  static func easeOut(_ progress: CGFloat) -> CGFloat {
    1 - (1 - progress) * (1 - progress)
  }

  // Finish the outgoing symbol before the editor can draw beneath it.
  static func searchOpacities(progress: CGFloat) -> (icon: CGFloat, field: CGFloat) {
    let handoff: CGFloat = 0.35
    return (max(0, 1 - progress / handoff), min(1, max(0, (progress - handoff) / 0.32)))
  }

  static func width(
    _ progress: CGFloat, expandedWidth: CGFloat = LibraryShellMetrics.modernTitlebarExpandedSearchWidth
  ) -> CGFloat {
    let diameter = LibraryShellMetrics.unifiedToolbarControlDiameter
    return diameter + (expandedWidth - diameter) * progress
  }

  static func progress(
    width: CGFloat, expandedWidth: CGFloat = LibraryShellMetrics.modernTitlebarExpandedSearchWidth
  ) -> CGFloat {
    let diameter = LibraryShellMetrics.unifiedToolbarControlDiameter
    return min(1, max(0, (width - diameter) / max(1, expandedWidth - diameter)))
  }
}

@available(macOS 26.0, *)
struct KeiraToolbarSearch: View {
  @Environment(\.appearsActive) private var appearsActive
  @Binding var text: String
  @Binding var expanded: Bool
  let prompt: String
  let geometry: ToolbarSearchGeometry
  let onTransition: (Bool) -> Void
  private let diameter = LibraryShellMetrics.unifiedToolbarControlDiameter

  var body: some View {
    GeometryReader { proxy in
      let progress = ToolbarSearchMotion.progress(width: proxy.size.width, expandedWidth: geometry.expandedWidth)
      control(width: proxy.size.width, progress: progress)
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .trailing)
    }
  }

  private func setExpanded(_ value: Bool) {
    // Start on the input event, before SwiftUI updates focus and the editor.
    onTransition(value)
    expanded = value
  }

  private func control(width: CGFloat, progress: CGFloat) -> some View {
    let (iconOpacity, fieldOpacity) = ToolbarSearchMotion.searchOpacities(progress: progress)
    // At the bare window minimum, keep the query and Clear button apart.
    // Use the endpoint so the magnifier never switches mid-animation.
    let showsMagnifier = geometry.expandedWidth >= 104
    // Keep the glass mounted as it widens. The text editor overlays the
    // button so editing and clearing never trigger a second press.
    return Button { setExpanded(true) } label: {
      Image(systemName: "magnifyingglass")
        .modifier(TitlebarSymbolActivity())
        .font(.system(size: 17))
        .frame(width: diameter, height: diameter)
        .scaleEffect(0.48 + 0.52 * iconOpacity)
        .opacity(iconOpacity)
        .frame(width: max(diameter, width), alignment: .trailing)
        .contentShape(Capsule())
    }
    .buttonStyle(TitlebarAccessoryButtonStyle(interactive: !expanded))
    .allowsHitTesting(!expanded)
    .accessibilityHidden(expanded)
    .accessibilityLabel(prompt)
    .help("\(prompt) (Command-F)")
    .overlay {
      HStack(spacing: 0) {
        Image(systemName: "magnifyingglass")
          .modifier(TitlebarSymbolActivity())
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
          .frame(width: showsMagnifier ? diameter : 12)
          .opacity(showsMagnifier ? 1 : 0)
          .accessibilityHidden(true)
        KeiraToolbarSearchTextField(
          text: $text, placeholder: geometry.expandedWidth < 200 ? "Search" : prompt, requestsFocus: expanded,
          onCancel: { text = ""; setExpanded(false) }
        )
        .frame(maxWidth: .infinity, minHeight: 22)
        .accessibilityLabel(prompt)
        .padding(.trailing, 4)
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
      .clipShape(Capsule())
      .opacity(fieldOpacity)
      .allowsHitTesting(expanded)
      .accessibilityHidden(!expanded)
    }
    .overlay {
      Capsule().strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor),
                             lineWidth: ToolbarSearchMotion.focusRingWidth)
        .padding(-ToolbarSearchMotion.focusRingWidth)
        // The display link owns geometry. Animate only the ring's opacity.
        .animation(.easeOut(duration: 0.14)) { ring in
          ring.opacity(expanded && appearsActive && progress >= 0.94 ? 1 : 0)
        }
        .allowsHitTesting(false)
    }
  }
}

/// The modern toolbar owns its icon, capsule, focus ring, and Liquid Glass in
/// SwiftUI. This bridge supplies only the editable text and reliable AppKit
/// first-responder behavior required inside an `NSToolbar` host.
struct KeiraToolbarSearchTextField: NSViewRepresentable {
  @Binding var text: String
  var placeholder = "Search"
  var requestsFocus = false
  var onCancel: () -> Void = {}

  func makeCoordinator() -> Coordinator {
    Coordinator(text: $text, onCancel: onCancel)
  }

  // Keep the native search semantics and let the surrounding glass supply
  // the magnifier, cancel button and focus ring.
  static func makeEditor() -> NSSearchField {
    let textField = NSSearchField()
    if let cell = textField.cell as? NSSearchFieldCell {
      cell.searchButtonCell = nil
      cell.cancelButtonCell = nil
    }
    textField.sendsSearchStringImmediately = true
    textField.recentsAutosaveName = nil
    textField.isBezeled = false
    textField.drawsBackground = false
    textField.focusRingType = .none
    textField.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    textField.maximumNumberOfLines = 1
    textField.lineBreakMode = .byTruncatingTail
    return textField
  }

  static func focus(_ field: NSSearchField) -> Bool {
    guard field.isEnabled, let window = field.window else { return false }
    // Moving between fullscreen and the regular titlebar can leave a stale
    // key loop. AutoFill walks it on focus, even for NSSearchField. Rebuild
    // once when opening the editor, never on keystrokes or animation ticks.
    window.recalculateKeyViewLoop()
    return window.makeFirstResponder(field)
  }

  func makeNSView(context: Context) -> NSSearchField {
    let textField = Self.makeEditor()
    textField.placeholderString = placeholder
    textField.delegate = context.coordinator
    return textField
  }

  func updateNSView(_ textField: NSSearchField, context: Context) {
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
        guard let textField, let coordinator else { return }
        coordinator.didRequestFocus = Self.focus(textField)
      }
    } else if !requestsFocus {
      context.coordinator.didRequestFocus = false
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSSearchFieldDelegate {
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
