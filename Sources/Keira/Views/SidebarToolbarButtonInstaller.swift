import AppKit
import SwiftUI

struct KeiraTitlebarDoubleClickGate {
  static let previousWallpaper = "keira.compact.previousWallpaper"
  static let nextWallpaper = "keira.compact.nextWallpaper"

  static func allowsRepeatedClicks(identifier: String?) -> Bool {
    identifier == previousWallpaper || identifier == nextWallpaper
  }

  private(set) var suppressesMouseUp = false

  mutating func shouldSuppress(
    eventType: NSEvent.EventType,
    clickCount: Int,
    isInsideInteractiveControl: Bool
  ) -> Bool {
    switch eventType {
    case .leftMouseDown:
      suppressesMouseUp = clickCount >= 2 && isInsideInteractiveControl
      return suppressesMouseUp
    case .leftMouseUp:
      guard suppressesMouseUp else { return false }
      suppressesMouseUp = false
      return true
    default:
      return false
    }
  }
}

@MainActor
protocol KeiraTitlebarGeometryConsumer: AnyObject {
  func setTrackedContentLeadingEdge(_ contentLeadingEdge: CGFloat?)
  func updateSearch(_ expanded: Bool?)
}

/// Relays split-view geometry directly to AppKit without making the entire
/// SwiftUI library tree observe every divider frame.
@MainActor
final class KeiraTitlebarGeometryRelay {
  let search = ToolbarSearchGeometry()
  private(set) var contentLeadingEdge: CGFloat?
  private weak var consumer: (any KeiraTitlebarGeometryConsumer)?

  func connect(_ consumer: any KeiraTitlebarGeometryConsumer) {
    self.consumer = consumer
    if let contentLeadingEdge {
      consumer.setTrackedContentLeadingEdge(contentLeadingEdge)
    }
  }

  func disconnect(_ consumer: any KeiraTitlebarGeometryConsumer) {
    guard self.consumer === consumer else { return }
    self.consumer = nil
  }

  func setSearchExpanded(_ expanded: Bool) {
    consumer?.updateSearch(expanded)
  }

  func updateContentLeadingEdge(_ contentLeadingEdge: CGFloat?) {
    guard optionalDistance(from: self.contentLeadingEdge, to: contentLeadingEdge) > 0.5 else {
      return
    }
    self.contentLeadingEdge = contentLeadingEdge
    consumer?.setTrackedContentLeadingEdge(contentLeadingEdge)
  }

  private func optionalDistance(from lhs: CGFloat?, to rhs: CGFloat?) -> CGFloat {
    switch (lhs, rhs) {
    case (.none, .none): 0
    case (.some(let lhs), .some(let rhs)): abs(lhs - rhs)
    case (.none, .some), (.some, .none): .infinity
    }
  }
}

/// Keeps the sidebar toggle in a fixed leading accessory and every other
/// control in one persistent trailing accessory. In full mode that accessory's
/// leading edge follows the live split-view boundary; compact mode can still
/// request a small fixed trailing width.
struct KeiraTitlebarControlsInstaller<TrailingControls: View>: NSViewRepresentable {
  let showsSidebarButton: Bool
  let searchExpanded: Binding<Bool>?
  let leadingControls: AnyView?
  let navigationClearance: CGFloat
  let toolbarLayout: LibraryShellMetrics.NativeToolbarLayout?
  let contentLeadingEdge: CGFloat?
  let trailingWidth: CGFloat
  let leadingControlsRevision: AnyHashable?
  let controlsRevision: AnyHashable?
  let geometryRelay: KeiraTitlebarGeometryRelay?
  let trailingBackdrop: AnyView?
  let trailingControls: TrailingControls
  let onToggleSidebar: () -> Void

  init(
    showsSidebarButton: Bool,
    searchExpanded: Binding<Bool>? = nil,
    leadingControls: AnyView? = nil,
    navigationClearance: CGFloat = 0,
    toolbarLayout: LibraryShellMetrics.NativeToolbarLayout? = nil,
    contentLeadingEdge: CGFloat? = nil,
    trailingWidth: CGFloat,
    leadingControlsRevision: AnyHashable? = nil,
    controlsRevision: AnyHashable? = nil,
    geometryRelay: KeiraTitlebarGeometryRelay? = nil,
    trailingBackdrop: AnyView? = nil,
    trailingControls: TrailingControls,
    onToggleSidebar: @escaping () -> Void
  ) {
    self.showsSidebarButton = showsSidebarButton
    self.searchExpanded = searchExpanded
    self.leadingControls = leadingControls
    self.navigationClearance = navigationClearance
    self.toolbarLayout = toolbarLayout
    self.contentLeadingEdge = contentLeadingEdge
    self.trailingWidth = trailingWidth
    self.leadingControlsRevision = leadingControlsRevision
    self.controlsRevision = controlsRevision
    self.geometryRelay = geometryRelay
    self.trailingBackdrop = trailingBackdrop
    self.trailingControls = trailingControls
    self.onToggleSidebar = onToggleSidebar
  }

  func makeNSView(context: Context) -> InstallingView {
    let view = InstallingView(
      showsSidebarButton: showsSidebarButton,
      leadingControls: leadingControls,
      contentLeadingEdge: contentLeadingEdge,
      trailingWidth: trailingWidth,
      leadingControlsRevision: leadingControlsRevision,
      controlsRevision: controlsRevision,
      trailingBackdrop: trailingBackdrop,
      trailingControls: AnyView(trailingControls),
      onToggleSidebar: onToggleSidebar
    )
    view.toolbarLayout = toolbarLayout
    view.navigationClearance = navigationClearance
    view.updateSearch(searchExpanded?.wrappedValue)
    view.connect(to: geometryRelay)
    return view
  }

  func updateNSView(_ nsView: InstallingView, context: Context) {
    nsView.toolbarLayout = toolbarLayout
    nsView.navigationClearance = navigationClearance
    nsView.connect(to: geometryRelay)
    nsView.updateSearch(searchExpanded?.wrappedValue)
    nsView.update(
      showsSidebarButton: showsSidebarButton,
      leadingControls: leadingControls,
      contentLeadingEdge: contentLeadingEdge,
      trailingWidth: trailingWidth,
      leadingControlsRevision: leadingControlsRevision,
      controlsRevision: controlsRevision,
      trailingBackdrop: trailingBackdrop,
      trailingControls: AnyView(trailingControls),
      onToggleSidebar: onToggleSidebar
    )
  }

  static func dismantleNSView(_ nsView: InstallingView, coordinator: Void) {
    nsView.tearDown()
  }

  final class InstallingView: NSView, KeiraTitlebarGeometryConsumer {
    var toolbarLayout: LibraryShellMetrics.NativeToolbarLayout? {
      didSet {
        if oldValue != toolbarLayout { updateAccessoryFrames() }
      }
    }
    var navigationClearance: CGFloat = 0 {
      didSet {
        if oldValue != navigationClearance { updateAccessoryFrames() }
      }
    }
    private var showsSidebarButton: Bool
    private var leadingControls: AnyView?
    private var contentLeadingEdge: CGFloat?
    private var trailingWidth: CGFloat
    private var leadingControlsRevision: AnyHashable?
    private var controlsRevision: AnyHashable?
    private var trailingBackdrop: AnyView?
    private var trailingControls: AnyView
    var onToggleSidebar: () -> Void

    private weak var installedWindow: NSWindow?
    private var leadingAccessoryController: NSTitlebarAccessoryViewController?
    private var trailingAccessoryController: NSTitlebarAccessoryViewController?
    private var leadingAccessoryShell: LeadingAccessoryShell? {
      willSet {
        leadingAccessoryShell?.onOriginChange = nil
        sidebarBackdrop?.removeFromSuperview()
        sidebarBackdrop = nil
      }
    }
    private var sidebarBackdrop: KeiraSidebarMaterial.SidebarSurface?
    private var trailingAccessoryShell: TrailingAccessoryShell?
    private var leadingHost: NSHostingView<AnyView>?
    private var trailingHost: NSHostingView<AnyView>?
    private var trailingBackdropHost: TitlebarBackdropHostingView?
    private var pendingSidebarItemRemovals: Set<ObjectIdentifier> = []
    private weak var geometryRelay: KeiraTitlebarGeometryRelay?
    private var installationGeneration = UUID()
    private var windowObservers: [NSObjectProtocol] = []
    private var mouseEventMonitor: Any?
    private var doubleClickGate = KeiraTitlebarDoubleClickGate()

    init(
      showsSidebarButton: Bool,
      leadingControls: AnyView? = nil,
      contentLeadingEdge: CGFloat? = nil,
      trailingWidth: CGFloat,
      leadingControlsRevision: AnyHashable? = nil,
      controlsRevision: AnyHashable? = nil,
      trailingBackdrop: AnyView? = nil,
      trailingControls: AnyView,
      onToggleSidebar: @escaping () -> Void
    ) {
      self.showsSidebarButton = showsSidebarButton
      self.leadingControls = leadingControls
      self.contentLeadingEdge = contentLeadingEdge
      self.trailingWidth = trailingWidth
      self.leadingControlsRevision = leadingControlsRevision
      self.controlsRevision = controlsRevision
      self.trailingBackdrop = trailingBackdrop
      self.trailingControls = trailingControls
      self.onToggleSidebar = onToggleSidebar
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      removeWindowObservers()
      if let window {
        installWindowObservers(on: window)
        scheduleInstallation()
      } else {
        tearDown()
      }
    }

    func update(
      showsSidebarButton: Bool,
      leadingControls: AnyView? = nil,
      contentLeadingEdge: CGFloat? = nil,
      trailingWidth: CGFloat,
      leadingControlsRevision: AnyHashable? = nil,
      controlsRevision: AnyHashable? = nil,
      trailingBackdrop: AnyView? = nil,
      trailingControls: AnyView,
      onToggleSidebar: @escaping () -> Void
    ) {
      let sidebarButtonVisibilityChanged = self.showsSidebarButton != showsSidebarButton
      let contentLeadingEdgeChanged =
        optionalDistance(
          from: self.contentLeadingEdge,
          to: contentLeadingEdge
        ) > 0.5
      let trailingWidthChanged = abs(self.trailingWidth - trailingWidth) > 0.5
      // Omitting a revision preserves the original always-refresh behavior for
      // standalone/internal callers. ContentView supplies a concrete revision
      // so geometry-only split-divider updates can skip hosted SwiftUI work.
      let controlsChanged =
        controlsRevision == nil
        || self.controlsRevision != controlsRevision
      let leadingControlsChanged =
        leadingControlsRevision == nil
        ? controlsChanged
        : self.leadingControlsRevision != leadingControlsRevision
      self.showsSidebarButton = showsSidebarButton
      self.contentLeadingEdge = contentLeadingEdge
      self.trailingWidth = trailingWidth
      self.onToggleSidebar = onToggleSidebar
      if leadingControlsChanged {
        self.leadingControlsRevision = leadingControlsRevision
        self.leadingControls = leadingControls
        leadingHost?.rootView = resolvedLeadingControls
      }
      if controlsChanged {
        self.controlsRevision = controlsRevision
        self.trailingBackdrop = trailingBackdrop
        self.trailingControls = trailingControls
        // The incoming search view derives progress from its proposal.
        // Never give it the outgoing compact navigation width for one frame.
        if sidebarButtonVisibilityChanged, let searchWidth {
          let width = ToolbarSearchMotion.accessoryWidth(for: searchWidth)
          trailingAccessoryShell?.contentWidth = width
          trailingHost?.setFrameSize(NSSize(
            width: width + ToolbarSearchMotion.leadingOverflow(for: searchWidth),
            height: LibraryShellMetrics.unifiedToolbarHeight
          ))
        }
        trailingHost?.rootView = trailingControls
        if let trailingBackdrop {
          trailingBackdropHost?.rootView = trailingBackdrop
        }
      }
      if installedWindow == nil {
        scheduleInstallation()
      } else if sidebarButtonVisibilityChanged, let window = installedWindow {
        // Change both slots in the same layout pass as the SwiftUI toolbar.
        // Deferring a mode switch leaves the wide compact accessory in the
        // expanded toolbar for a frame, forcing AppKit to display overflow.
        // First release the outgoing allocation, then add the leading item.
        if showsSidebarButton { updateAccessoryFrames() }
        installOrUpdateLeadingAccessory(on: window)
        installOrUpdateTrailingAccessory(on: window)
        updateAccessoryFrames()
      } else if contentLeadingEdgeChanged || trailingWidthChanged || controlsChanged {
        updateAccessoryFrames()
        if controlsChanged {
          DispatchQueue.main.async { [weak self] in
            self?.updateAccessoryFrames()
          }
        }
      }
    }

    private func optionalDistance(from lhs: CGFloat?, to rhs: CGFloat?) -> CGFloat {
      switch (lhs, rhs) {
      case (.none, .none): 0
      case (.some(let lhs), .some(let rhs)): abs(lhs - rhs)
      case (.none, .some), (.some, .none): .infinity
      }
    }

    private var searchExpanded: Bool?
    private var searchWidth: CGFloat?
    private var searchAnimation: KeiraNativeSplitView.SidebarDisplayLinkAnimation?

    // Size the AppKit accessory itself, so the system toolbar and its
    // trailing neighbor share the same layout pass on every display tick.
    func updateSearch(_ expanded: Bool?) {
      guard expanded != searchExpanded else { return }
      searchExpanded = expanded
      searchAnimation?.invalidate()
      searchAnimation = nil
      guard let expanded else { searchWidth = nil; return }
      let target = ToolbarSearchMotion.width(expanded ? 1 : 0)
      guard let start = searchWidth, let shell = trailingAccessoryShell else {
        searchWidth = target
        return
      }
      let animation = KeiraNativeSplitView.SidebarDisplayLinkAnimation(
        view: shell, duration: ToolbarSearchMotion.duration,
        startPosition: start, endPosition: target, timing: ToolbarSearchMotion.easeOut
      ) { [weak self] width in
        self?.searchWidth = width
        self?.updateAccessoryFrames()
      } completion: { [weak self] in
        self?.searchWidth = target
        self?.searchAnimation = nil
        self?.updateAccessoryFrames()
      }
      searchAnimation = animation
      animation.start()
    }

    func tearDown() {
      searchAnimation?.invalidate()
      searchAnimation = nil
      installationGeneration = UUID()
      geometryRelay?.disconnect(self)
      geometryRelay = nil
      removeWindowObservers()
      removeAccessory(leadingAccessoryController, from: installedWindow)
      removeAccessory(trailingAccessoryController, from: installedWindow)
      leadingAccessoryController = nil
      trailingAccessoryController = nil
      leadingAccessoryShell = nil
      trailingAccessoryShell = nil
      leadingHost = nil
      trailingHost = nil
      trailingBackdropHost?.removeFromSuperview()
      trailingBackdropHost = nil
      pendingSidebarItemRemovals.removeAll()
      removeMouseEventMonitor()
      installedWindow = nil
    }

    func connect(to geometryRelay: KeiraTitlebarGeometryRelay?) {
      guard self.geometryRelay !== geometryRelay else { return }
      self.geometryRelay?.disconnect(self)
      self.geometryRelay = geometryRelay
      geometryRelay?.connect(self)
    }

    func setTrackedContentLeadingEdge(_ contentLeadingEdge: CGFloat?) {
      guard optionalDistance(from: self.contentLeadingEdge, to: contentLeadingEdge) > 0.5 else {
        return
      }
      self.contentLeadingEdge = contentLeadingEdge
      updateAccessoryFrames()
    }

    private func installWindowObservers(on window: NSWindow) {
      let center = NotificationCenter.default
      for name in [
        NSWindow.didResizeNotification,
        NSWindow.didEnterFullScreenNotification,
        NSWindow.didExitFullScreenNotification,
        NSWindow.didChangeBackingPropertiesNotification,
      ] {
        windowObservers.append(
          center.addObserver(
            forName: name,
            object: window,
            queue: .main
          ) { [weak self] _ in
            MainActor.assumeIsolated {
              self?.updateAccessoryFrames()
            }
          }
        )
      }

      // NavigationSplitView may republish its synthesized sidebar item when
      // another toolbar control changes width (notably the expanding search
      // field). Suppress it before paint, then remove it after the will-add
      // transaction; on macOS 27 an isHidden item still reserves one complete
      // toolbar pitch and leaves a ghost accessibility action.
      center.addObserver(
        self,
        selector: #selector(toolbarWillAddItem(_:)),
        name: NSToolbar.willAddItemNotification,
        object: nil
      )

      installMouseEventMonitor()
    }

    private func removeWindowObservers() {
      let center = NotificationCenter.default
      windowObservers.forEach(center.removeObserver)
      windowObservers.removeAll()
      center.removeObserver(
        self,
        name: NSToolbar.willAddItemNotification,
        object: nil
      )
      removeMouseEventMonitor()
    }

    private func installMouseEventMonitor() {
      removeMouseEventMonitor()
      mouseEventMonitor = NSEvent.addLocalMonitorForEvents(
        matching: [.leftMouseDown, .leftMouseUp]
      ) { [weak self] event in
        let shouldSuppress = MainActor.assumeIsolated {
          self?.shouldSuppressMouseEvent(event) ?? false
        }
        return shouldSuppress ? nil : event
      }
    }

    private func removeMouseEventMonitor() {
      if let mouseEventMonitor {
        NSEvent.removeMonitor(mouseEventMonitor)
        self.mouseEventMonitor = nil
      }
      doubleClickGate = KeiraTitlebarDoubleClickGate()
    }

    private func shouldSuppressMouseEvent(_ event: NSEvent) -> Bool {
      guard let window = installedWindow, event.window === window else { return false }
      let isInsideInteractiveControl =
        event.type == .leftMouseDown
        && event.clickCount >= 2
        && shouldGateTitlebarControl(at: event.locationInWindow, in: window)
      return doubleClickGate.shouldSuppress(
        eventType: event.type,
        clickCount: event.clickCount,
        isInsideInteractiveControl: isInsideInteractiveControl
      )
    }

    private func shouldGateTitlebarControl(
      at windowPoint: NSPoint,
      in window: NSWindow
    ) -> Bool {
      let screenPoint = window.convertPoint(toScreen: windowPoint)
      guard isInsideInstalledAccessory(windowPoint, in: window),
        let hit = window.accessibilityHitTest(screenPoint)
      else { return false }
      return Self.shouldGateAccessibilityElement(hit)
    }

    private func isInsideInstalledAccessory(
      _ windowPoint: NSPoint,
      in window: NSWindow
    ) -> Bool {
      [leadingAccessoryController, trailingAccessoryController]
        .compactMap { $0?.view }
        .contains { accessoryView in
          guard accessoryView.frame.width > 0 else { return false }
          let point = accessoryView.convert(windowPoint, from: nil)
          return accessoryView.bounds.contains(point)
        }
    }

    static func shouldGateAccessibilityElement(_ element: Any) -> Bool {
      var current: Any? = element
      let identifierSelector = NSSelectorFromString("accessibilityIdentifier")
      let roleSelector = NSSelectorFromString("accessibilityRole")
      let parentSelector = NSSelectorFromString("accessibilityParent")
      let interactiveRoles: Set<String> = [
        NSAccessibility.Role.button.rawValue,
        NSAccessibility.Role.menuButton.rawValue,
        NSAccessibility.Role.popUpButton.rawValue,
        NSAccessibility.Role.checkBox.rawValue,
        NSAccessibility.Role.radioButton.rawValue,
        NSAccessibility.Role.slider.rawValue,
        NSAccessibility.Role.textField.rawValue,
      ]
      for _ in 0..<12 {
        guard let object = current as? NSObject else { return false }
        // Leave repeated navigation clicks on the normal Button path. Keep
        // double-click suppression on unrelated titlebar controls.
        if object.responds(to: identifierSelector),
          KeiraTitlebarDoubleClickGate.allowsRepeatedClicks(
            identifier: object.perform(identifierSelector)?.takeUnretainedValue() as? String
          )
        {
          return false
        }
        if object.responds(to: roleSelector),
          let role = object.perform(roleSelector)?.takeUnretainedValue() as? String,
          interactiveRoles.contains(role)
        {
          return true
        }
        guard object.responds(to: parentSelector) else { return false }
        current = object.perform(parentSelector)?.takeUnretainedValue()
      }
      return false
    }

    @objc private func toolbarWillAddItem(_ notification: Notification) {
      guard let window = installedWindow,
        let toolbar = notification.object as? NSToolbar,
        toolbar === window.toolbar,
        let item = notification.userInfo?[NSToolbarUserInfoKey.itemKey]
          as? NSToolbarItem,
        isSidebarToggleItem(item)
      else { return }
      if #available(macOS 15.0, *) {
        item.isHidden = true
      }
      scheduleSidebarItemRemoval(item, from: toolbar)
    }

    private func scheduleSidebarItemRemoval(
      _ item: NSToolbarItem,
      from toolbar: NSToolbar
    ) {
      let identity = ObjectIdentifier(item)
      guard pendingSidebarItemRemovals.insert(identity).inserted else { return }
      DispatchQueue.main.async { [weak self, weak toolbar, weak item] in
        guard let self else { return }
        defer { self.pendingSidebarItemRemovals.remove(identity) }
        guard let toolbar, let item,
          let index = toolbar.items.firstIndex(where: { $0 === item })
        else { return }
        toolbar.removeItem(at: index)
      }
    }

    private func scheduleInstallation(remainingAttempts: Int = 12) {
      installationGeneration = UUID()
      let generation = installationGeneration
      DispatchQueue.main.async { [weak self] in
        self?.installIfAvailable(
          generation: generation,
          remainingAttempts: remainingAttempts
        )
      }
    }

    private func installIfAvailable(generation: UUID, remainingAttempts: Int) {
      guard installationGeneration == generation else { return }
      // A newly created Settings scene can expose its NSWindow one run-loop
      // turn before SwiftUI attaches the unified toolbar. Installing a
      // titlebar accessory in that gap makes AppKit allocate a separate,
      // lower accessory row until the window is reopened. Wait for the
      // toolbar so the first installation uses the final titlebar geometry.
      guard let window, window.toolbar != nil else {
        guard remainingAttempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
          self?.installIfAvailable(
            generation: generation,
            remainingAttempts: remainingAttempts - 1
          )
        }
        return
      }

      if installedWindow !== window {
        removeAccessory(leadingAccessoryController, from: installedWindow)
        removeAccessory(trailingAccessoryController, from: installedWindow)
        leadingAccessoryController = nil
        trailingAccessoryController = nil
        leadingAccessoryShell = nil
        trailingAccessoryShell = nil
        leadingHost = nil
        trailingHost = nil
        trailingBackdropHost?.removeFromSuperview()
        trailingBackdropHost = nil
        installedWindow = window
      }

      removeNativeSidebarToggle(in: window)
      installOrUpdateLeadingAccessory(on: window)
      installOrUpdateTrailingAccessory(on: window)
      updateAccessoryFrames()
    }

    private func installOrUpdateLeadingAccessory(on window: NSWindow) {
      guard showsSidebarButton else {
        removeAccessory(leadingAccessoryController, from: window)
        leadingAccessoryController = nil
        leadingAccessoryShell = nil
        leadingHost = nil
        return
      }

      if leadingAccessoryController == nil {
        let host = NSHostingView(
          rootView: resolvedLeadingControls
        )
        host.sizingOptions = []
        let shell = LeadingAccessoryShell(host: host)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .leading
        if #available(macOS 26.1, *) {
          accessory.preferredScrollEdgeEffectStyle = .soft
        }
        accessory.view = shell
        shell.onOriginChange = { [weak self] in
          guard let self, self.installedWindow?.styleMask.contains(.fullScreen) == true else { return }
          self.updateAccessoryFrames()
        }
        leadingAccessoryShell = shell
        leadingHost = host
        leadingAccessoryController = accessory
        window.addTitlebarAccessoryViewController(accessory)
      }
    }

    private func installOrUpdateTrailingAccessory(on window: NSWindow) {
      // Expanded library actions belong to NSToolbar. Leave the trailing
      // edge unoccupied until compact navigation needs the accessory.
      guard trailingWidth > 0 else {
        removeAccessory(trailingAccessoryController, from: window)
        trailingAccessoryController = nil
        trailingAccessoryShell = nil
        trailingHost = nil
        trailingBackdropHost?.removeFromSuperview()
        trailingBackdropHost = nil
        return
      }
      if trailingAccessoryController == nil {
        let host = NSHostingView(rootView: trailingControls)
        host.sizingOptions = []
        let backdropHost = trailingBackdrop.map { backdrop in
          let host = TitlebarBackdropHostingView(rootView: backdrop)
          host.sizingOptions = []
          return host
        }
        let shell = TrailingAccessoryShell(host: host)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = shell
        trailingAccessoryShell = shell
        trailingHost = host
        trailingBackdropHost = backdropHost
        trailingAccessoryController = accessory
        window.addTitlebarAccessoryViewController(accessory)
        DispatchQueue.main.async { [weak self] in
          self?.updateAccessoryFrames()
        }
      }
    }

    private func updateAccessoryFrames() {
      let windowWidth =
        installedWindow?.frame.width
        ?? window?.frame.width
        ?? (trailingWidth + LibraryShellMetrics.trafficLightReservedWidth)
      // AppKit keeps a gap between accessories even after the sidebar collapses.
      // Reserve it when the leading shell reaches the toggle's minimum width.
      let minimumLeadingEdge =
        showsSidebarButton
        ? LibraryShellMetrics.sidebarButtonLeadingEdge
          + LibraryShellMetrics.unifiedToolbarControlDiameter
          + LibraryShellMetrics.unifiedToolbarTrailingInset
        : LibraryShellMetrics.trafficLightReservedWidth
      let resolvedTrailingWidth: CGFloat
      let rawSurfaceLeadingEdge: CGFloat?
      var leadingOverflow: CGFloat = 0
      if let searchWidth {
        let limit = toolbarLayout.map {
          LibraryShellMetrics.nativeToolbarSearchWidth(
            windowWidth: windowWidth, sidebarWidth: contentLeadingEdge ?? 0, layout: $0
          )
        } ?? LibraryShellMetrics.modernTitlebarExpandedSearchWidth
        let progress = ToolbarSearchMotion.progress(width: searchWidth)
        let width = ToolbarSearchMotion.width(progress, expandedWidth: limit)
        geometryRelay?.search.expandedWidth = limit
        resolvedTrailingWidth = ToolbarSearchMotion.accessoryWidth(for: width)
        leadingOverflow = ToolbarSearchMotion.leadingOverflow(for: width)
        rawSurfaceLeadingEdge = nil
      } else if let contentLeadingEdge {
        let maximumLeadingEdge = max(
          minimumLeadingEdge,
          windowWidth - LibraryShellMetrics.minimumModernTitlebarContentWidth
        )
        let resolvedLeadingEdge = min(
          max(contentLeadingEdge, minimumLeadingEdge),
          maximumLeadingEdge
        )
        resolvedTrailingWidth = max(
          LibraryShellMetrics.minimumModernTitlebarContentWidth,
          windowWidth - resolvedLeadingEdge
        )
        rawSurfaceLeadingEdge = min(max(contentLeadingEdge, 0), windowWidth)
      } else {
        let availableWidth = max(
          LibraryShellMetrics.unifiedToolbarControlDiameter,
          windowWidth - minimumLeadingEdge
        )
        resolvedTrailingWidth = min(trailingWidth, availableWidth)
        rawSurfaceLeadingEdge = nil
      }

      // Removal is deliberately deferred out of SwiftUI's update pass. Keep
      // the installed accessory at a valid toolbar pitch until that removal;
      // collapsing its shell to zero first makes AppKit break a private
      // titlebar constraint during full-to-compact transitions.
      // In full screen AppKit moves the accessory when it hides the lights.
      let accessoryOrigin: CGFloat
      if installedWindow?.styleMask.contains(.fullScreen) == true,
        let shell = leadingAccessoryShell, shell.window != nil {
        // The detached toolbar briefly reports intermediate positions
        // while the standard window buttons slide into view.
        accessoryOrigin = max(0, shell.convert(shell.bounds, to: nil).minX)
      } else {
        accessoryOrigin = LibraryShellMetrics.sidebarButtonLeadingEdge
      }
      if let shell = leadingAccessoryShell {
        let buttonEdge = Self.leadingAccessoryWidth(
          contentLeadingEdge: contentLeadingEdge, accessoryOrigin: accessoryOrigin)
        // Clamp the button and the next toolbar item independently. The
        // divider clearance shrinks away as the button reaches the lights.
        let width = Self.leadingAccessoryWidth(
          contentLeadingEdge: contentLeadingEdge.map { $0 + navigationClearance },
          accessoryOrigin: accessoryOrigin)
        shell.navigationClearance = width - buttonEdge
        shell.frame = CGRect(x: 0, y: 0, width: width, height: LibraryShellMetrics.unifiedToolbarHeight)
      }
      updateSidebarBackdrop(windowWidth: windowWidth)
      trailingAccessoryShell?.frame = CGRect(
        x: 0,
        y: 0,
        width: resolvedTrailingWidth,
        height: LibraryShellMetrics.unifiedToolbarHeight
      )
      trailingAccessoryShell?.leadingOverflow = leadingOverflow
      trailingAccessoryShell?.contentWidth = resolvedTrailingWidth
      // Settings centers its heading over the detail pane. Once the toggle
      // reaches the traffic lights, the native accessory stops growing, but
      // the detail pane continues all the way to the window edge.
      trailingAccessoryShell?.centerOffset = rawSurfaceLeadingEdge.map {
        ($0 - (windowWidth - resolvedTrailingWidth)) / 2
      } ?? 0
      if let rawSurfaceLeadingEdge {
        updateTitlebarBackdrop(
          leadingEdgeInWindow: rawSurfaceLeadingEdge,
          windowWidth: windowWidth
        )
      } else {
        // Compact and transition phases have no tracked split boundary. The
        // unified material still spans the complete titlebar in those phases.
        updateTitlebarBackdrop(
          leadingEdgeInWindow: 0,
          windowWidth: windowWidth
        )
      }
    }

    static func leadingAccessoryWidth(
      contentLeadingEdge: CGFloat?,
      accessoryOrigin: CGFloat = LibraryShellMetrics.sidebarButtonLeadingEdge
    ) -> CGFloat {
      let inset = LibraryShellMetrics.unifiedToolbarTrailingInset
      let minimumWidth = LibraryShellMetrics.unifiedToolbarControlDiameter
        + max(0, 16 - accessoryOrigin)
      return max(minimumWidth, (contentLeadingEdge ?? 0) - accessoryOrigin - inset)
    }

    // AppKit lifts the full-screen toolbar into another window, obscuring
    // the sidebar beneath it. Match the split boundary in that window.
    private func updateSidebarBackdrop(windowWidth: CGFloat) {
      guard installedWindow?.styleMask.contains(.fullScreen) == true,
        let shell = leadingAccessoryShell, let edge = contentLeadingEdge, edge > 0,
        let attachment = titlebarBackdropAttachment(for: shell, windowWidth: windowWidth)
      else {
        sidebarBackdrop?.removeFromSuperview()
        sidebarBackdrop = nil
        return
      }
      let container = attachment.container
      let backdrop = sidebarBackdrop ?? KeiraSidebarMaterial.SidebarSurface(toolbar: true)
      if backdrop.superview !== container {
        backdrop.removeFromSuperview()
        container.addSubview(backdrop, positioned: .below, relativeTo: attachment.accessoryBranch)
        sidebarBackdrop = backdrop
      }
      let row = container.convert(shell.bounds, from: shell)
      backdrop.frame = CGRect(x: container.convert(NSPoint.zero, from: nil).x,
                              y: row.minY, width: edge, height: row.height)
    }

    private func updateTitlebarBackdrop(
      leadingEdgeInWindow: CGFloat,
      windowWidth: CGFloat
    ) {
      guard let shell = trailingAccessoryShell,
        let backdropHost = trailingBackdropHost
      else { return }

      guard let attachment = titlebarBackdropAttachment(for: shell, windowWidth: windowWidth)
      else {
        return
      }

      let backgroundAnchor = lowestAccessoryBranch(
        trailingBranch: attachment.accessoryBranch,
        in: attachment.container
      )
      if backdropHost.superview !== attachment.container {
        backdropHost.removeFromSuperview()
        attachment.container.addSubview(
          backdropHost,
          positioned: .below,
          relativeTo: backgroundAnchor
        )
      } else if let backdropIndex = attachment.container.subviews.firstIndex(
        where: { $0 === backdropHost }
      ),
        let anchorIndex = attachment.container.subviews.firstIndex(
          where: { $0 === backgroundAnchor }
        ), backdropIndex > anchorIndex
      {
        backdropHost.removeFromSuperview()
        attachment.container.addSubview(
          backdropHost,
          positioned: .below,
          relativeTo: backgroundAnchor
        )
      }

      let shellFrame = attachment.container.convert(shell.bounds, from: shell)
      let leadingPoint = attachment.container.convert(
        NSPoint(x: leadingEdgeInWindow, y: 0),
        from: nil
      )
      let trailingPoint = attachment.container.convert(
        NSPoint(x: windowWidth, y: 0),
        from: nil
      )
      backdropHost.isHidden = false
      backdropHost.frame = CGRect(
        x: leadingPoint.x,
        y: shellFrame.minY,
        width: max(0, trailingPoint.x - leadingPoint.x),
        height: LibraryShellMetrics.unifiedToolbarHeight
      )
    }

    private func titlebarBackdropAttachment(
      for shell: NSView,
      windowWidth: CGFloat
    ) -> (container: NSView, accessoryBranch: NSView)? {
      var branch = shell
      var ancestor = shell.superview
      while let candidate = ancestor {
        if candidate.bounds.width >= windowWidth - 1 {
          return (candidate, branch)
        }
        branch = candidate
        ancestor = candidate.superview
      }
      return nil
    }

    private func lowestAccessoryBranch(
      trailingBranch: NSView,
      in container: NSView
    ) -> NSView {
      guard let leadingAccessoryShell,
        let leadingBranch = directBranch(
          containing: leadingAccessoryShell,
          in: container
        ),
        let trailingIndex = container.subviews.firstIndex(where: {
          $0 === trailingBranch
        }),
        let leadingIndex = container.subviews.firstIndex(where: {
          $0 === leadingBranch
        })
      else { return trailingBranch }
      return leadingIndex < trailingIndex ? leadingBranch : trailingBranch
    }

    private func directBranch(
      containing descendant: NSView,
      in container: NSView
    ) -> NSView? {
      var branch = descendant
      while let parent = branch.superview, parent !== container {
        branch = parent
      }
      return branch.superview === container ? branch : nil
    }

    var titlebarBackdropFrameInWindow: CGRect? {
      guard let trailingBackdropHost, trailingBackdropHost.superview != nil else {
        return nil
      }
      return trailingBackdropHost.convert(trailingBackdropHost.bounds, to: nil)
    }

    var isLeadingAccessoryAboveBackdrop: Bool {
      guard let trailingBackdropHost,
        let container = trailingBackdropHost.superview,
        let leadingAccessoryShell,
        let leadingBranch = directBranch(
          containing: leadingAccessoryShell,
          in: container
        ),
        let backdropIndex = container.subviews.firstIndex(where: {
          $0 === trailingBackdropHost
        }),
        let leadingIndex = container.subviews.firstIndex(where: {
          $0 === leadingBranch
        })
      else { return false }
      return leadingIndex > backdropIndex
    }

    private var resolvedLeadingControls: AnyView {
      if let leadingControls {
        return AnyView(leadingControls)
      }
      return AnyView(
        KeiraInstalledSidebarToolbarButton { [weak self] in
          self?.onToggleSidebar()
        }
      )
    }

    /// AppKit anchors this shell immediately after the traffic lights. The
    /// shell grows with the sidebar, while its fixed-size host remains pinned
    /// to the trailing edge like the Photos sidebar button.
    final class LeadingAccessoryShell: NSView {
      override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        // Track the accessory's container during the reveal, before didUpdate.
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
        if let superview {
          center.addObserver(self, selector: #selector(checkOrigin),
            name: NSView.frameDidChangeNotification, object: superview)
        }
      }

      var onOriginChange: (() -> Void)?
      private var lastOrigin: CGFloat?

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
        lastOrigin = nil
        if let window {
          NotificationCenter.default.addObserver(self, selector: #selector(checkOrigin),
            name: NSWindow.didUpdateNotification, object: window)
        }
      }

      // The traffic lights can appear and disappear without resizing the window.
      @objc private func checkOrigin() {
        let origin = convert(bounds, to: nil).minX
        guard lastOrigin != origin else { return }
        lastOrigin = origin
        onOriginChange?()
      }

      var navigationClearance: CGFloat = 0 {
        didSet { if oldValue != navigationClearance { needsLayout = true } }
      }
      let host: NSHostingView<AnyView>

      init(host: NSHostingView<AnyView>) {
        self.host = host
        super.init(frame: .zero)
        addSubview(host)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
      }

      override func layout() {
        super.layout()
        let controlWidth = min(
          bounds.width,
          LibraryShellMetrics.unifiedToolbarControlDiameter
        )
        host.frame = CGRect(
          x: max(0, bounds.maxX - controlWidth - navigationClearance),
          y: bounds.minY,
          width: controlWidth,
          height: bounds.height
        )
      }
    }

    /// AppKit can expand a trailing titlebar accessory's actual view back into
    /// the traffic-light region even after its requested frame is narrowed.
    /// Keep the hosted SwiftUI toolbar right-anchored in an explicit viewport
    /// so its leading edge still follows the split boundary.
    final class TrailingAccessoryShell: NSView {
      let host: NSHostingView<AnyView>
      var contentWidth: CGFloat = 0 {
        didSet { if oldValue != contentWidth { needsLayout = true } }
      }
      var centerOffset: CGFloat = 0 {
        didSet { if oldValue != centerOffset { needsLayout = true } }
      }

      // AppKit already inserts the inter-group gap. Borrow it for the
      // press effect without reserving extra space in the toolbar.
      var leadingOverflow: CGFloat = 0 {
        didSet {
          guard oldValue != leadingOverflow else { return }
          clipsToBounds = leadingOverflow == 0
          layer?.masksToBounds = clipsToBounds
          needsLayout = true
        }
      }

      init(host: NSHostingView<AnyView>) {
        self.host = host
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(host)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
      }

      override func layout() {
        super.layout()
        let viewportWidth = min(max(0, contentWidth), bounds.width) + leadingOverflow
        host.frame = CGRect(
          x: bounds.maxX - viewportWidth + centerOffset,
          y: bounds.minY,
          width: viewportWidth,
          height: bounds.height
        )
      }
    }

    final class TitlebarBackdropHostingView: NSHostingView<AnyView> {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private func removeAccessory(
      _ accessory: NSTitlebarAccessoryViewController?,
      from window: NSWindow?
    ) {
      guard let accessory, let window,
        let index = window.titlebarAccessoryViewControllers.firstIndex(where: {
          $0 === accessory
        })
      else { return }
      window.removeTitlebarAccessoryViewController(at: index)
    }

    /// NavigationSplitView can synthesize its default item after SwiftUI's
    /// root-level `toolbar(removing:)` has already been resolved. A hidden item
    /// still owns layout and accessibility space on current macOS, so remove
    /// every non-tracking toggle while retaining the split tracking separator.
    private func removeNativeSidebarToggle(in window: NSWindow) {
      guard let toolbar = window.toolbar else { return }
      let indices = toolbar.items.indices
        .filter { isSidebarToggleItem(toolbar.items[$0]) }
        .reversed()
      for index in indices {
        if #available(macOS 15.0, *) {
          let item = toolbar.items[index]
          item.isHidden = true
        }
        toolbar.removeItem(at: index)
      }
    }

    private func isSidebarToggleItem(_ item: NSToolbarItem) -> Bool {
      let identifier = item.itemIdentifier.rawValue.lowercased()
      if identifier.contains("togglesidebar")
        || (identifier.contains("sidebar") && identifier.contains("toggle"))
      {
        return true
      }

      guard !(item is NSTrackingSeparatorToolbarItem) else { return false }
      if item.itemIdentifier == .toggleSidebar
        || item.action == #selector(NSSplitViewController.toggleSidebar(_:))
      {
        return true
      }

      // Labels and help text may mention a sidebar even when the
      // action changes the whole window mode.
      return false
    }
  }
}

private struct KeiraInstalledSidebarToolbarButton: View {
  let onToggle: () -> Void

  var body: some View {
    Button(action: onToggle) {
      Label("Toggle Library Sidebar", systemImage: "sidebar.leading")
        .labelStyle(.iconOnly)
    }
    .keiraCircularToolbarButtonStyle(fallbackStyle: .automatic)
    .help("Show or hide the library sidebar")
  }
}

/// Replaces the late sidebar item synthesized by `NavigationSplitView` with a
/// leading native toolbar item. Unlike an `NSTitlebarAccessoryViewController`,
/// this stays inside the unified toolbar row and does not add vertical inset.
struct KeiraSettingsToolbarInstaller: NSViewRepresentable {
  func makeNSView(context: Context) -> InstallingView {
    InstallingView()
  }

  func updateNSView(_ nsView: InstallingView, context: Context) {
    nsView.reconcileToolbar()
  }

  static func dismantleNSView(_ nsView: InstallingView, coordinator: Void) {
    nsView.tearDown()
  }

  final class InstallingView: NSView {
    private weak var installedWindow: NSWindow?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      tearDown()
      guard let window else { return }
      installedWindow = window
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(toolbarWillAddItem(_:)),
        name: NSToolbar.willAddItemNotification,
        object: nil
      )
      DispatchQueue.main.async { [weak self] in
        self?.reconcileToolbar()
      }
    }

    func tearDown() {
      NotificationCenter.default.removeObserver(self)
      installedWindow = nil
    }

    @objc private func toolbarWillAddItem(_ notification: Notification) {
      guard let window = installedWindow,
        let toolbar = notification.object as? NSToolbar,
        toolbar === window.toolbar
      else { return }
      DispatchQueue.main.async { [weak self, weak toolbar] in
        guard self?.installedWindow?.toolbar === toolbar else { return }
        self?.reconcileToolbar()
      }
    }

    func reconcileToolbar() {
      guard let toolbar = installedWindow?.toolbar else { return }
      for index in toolbar.items.indices
        .filter({ isSidebarToggleItem(toolbar.items[$0]) })
        .reversed()
      {
        if #available(macOS 15.0, *) {
          toolbar.items[index].isHidden = true
        }
        toolbar.removeItem(at: index)
      }

      guard
        let customIndex = toolbar.items.firstIndex(where: {
          $0.toolTip == "Show or hide settings navigation"
        }), customIndex != 0
      else { return }
      let identifier = toolbar.items[customIndex].itemIdentifier
      toolbar.removeItem(at: customIndex)
      toolbar.insertItem(withItemIdentifier: identifier, at: 0)
      if let insertedItem = toolbar.items.first(where: {
        $0.itemIdentifier == identifier
      }), #available(macOS 15.0, *) {
        insertedItem.isHidden = false
      }
    }

    private func isSidebarToggleItem(_ item: NSToolbarItem) -> Bool {
      let identifier = item.itemIdentifier.rawValue.lowercased()
      if identifier.contains("togglesidebar")
        || (identifier.contains("sidebar") && identifier.contains("toggle"))
      {
        return true
      }

      guard !(item is NSTrackingSeparatorToolbarItem) else { return false }
      if item.itemIdentifier == .toggleSidebar
        || item.action == #selector(NSSplitViewController.toggleSidebar(_:))
      {
        return true
      }

      let identity = [item.label, item.paletteLabel, item.toolTip ?? ""]
        .joined(separator: " ")
        .lowercased()
      return identity.contains("sidebar")
        && (identity.contains("show")
          || identity.contains("hide")
          || identity.contains("toggle"))
    }
  }
}
