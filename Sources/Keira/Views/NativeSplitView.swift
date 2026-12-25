import AppKit
import CoreImage
import QuartzCore
import SwiftUI

/// A narrow AppKit structural shell for Xcode-style sidebar and inspector
/// behavior. SwiftUI continues to own pane state and content; AppKit owns only
/// divider geometry, clipping, and the native collapse animations.
@MainActor
struct KeiraNativeSplitView: NSViewControllerRepresentable {
  @Binding var isSidebarPresented: Bool
  var isInspectorPresented: Binding<Bool>?

  let sidebarWidth: CGFloat
  let minimumSidebarWidth: CGFloat
  let maximumSidebarWidth: CGFloat
  let minimumContentWidth: CGFloat
  let inspectorWidth: CGFloat?
  let minimumInspectorWidth: CGFloat?
  let maximumInspectorWidth: CGFloat?
  let sidebarTopSafeAreaInset: CGFloat

  let sidebar: AnyView
  let content: AnyView
  let inspector: AnyView?
  var toolbarBackdrop: ToolbarBackdrop? = nil
  var showsOnlyInspector = false
  var pinsInspector = false

  var onDividerDragChange: (Bool) -> Void = { _ in }
  var onContentLeadingEdgeChange: (CGFloat) -> Void = { _ in }
  var onSidebarWidthChange: (CGFloat) -> Void = { _ in }
  var onInspectorWidthChange: (CGFloat) -> Void = { _ in }
  var onSidebarTransitionCompleted: () -> Void = {}
  var onInspectorTransitionCompleted: () -> Void = {}

  func makeCoordinator() -> Coordinator {
    Coordinator(
      isSidebarPresented: $isSidebarPresented,
      isInspectorPresented: isInspectorPresented,
      onContentLeadingEdgeChange: onContentLeadingEdgeChange,
      onSidebarWidthChange: onSidebarWidthChange,
      onInspectorWidthChange: onInspectorWidthChange,
      onSidebarTransitionCompleted: onSidebarTransitionCompleted,
      onInspectorTransitionCompleted: onInspectorTransitionCompleted
    )
  }

  func makeNSViewController(context: Context) -> Controller {
    let controller = Controller()
    controller.dividerDragChanged = onDividerDragChange
    controller.geometryDidChange = { [weak coordinator = context.coordinator] geometry in
      Task { @MainActor in
        coordinator?.receive(geometry)
      }
    }
    controller.contentLeadingEdgeDidChange = {
      [weak coordinator = context.coordinator] contentLeadingEdge in
      coordinator?.receiveContentLeadingEdge(contentLeadingEdge)
    }
    controller.sidebarTransitionDidComplete = { [weak coordinator = context.coordinator] in
      Task { @MainActor in
        coordinator?.sidebarTransitionDidComplete()
      }
    }
    controller.inspectorTransitionDidComplete = { [weak coordinator = context.coordinator] in
      Task { @MainActor in
        coordinator?.inspectorTransitionDidComplete()
      }
    }
    controller.install(
      sidebar: sidebar,
      content: content,
      inspector: inspector,
      isSidebarPresented: isSidebarPresented,
      isInspectorPresented: isInspectorPresented?.wrappedValue ?? false,
      sidebarWidth: sidebarWidth,
      minimumSidebarWidth: minimumSidebarWidth,
      maximumSidebarWidth: maximumSidebarWidth,
      minimumContentWidth: minimumContentWidth,
      inspectorWidth: inspectorWidth,
      minimumInspectorWidth: minimumInspectorWidth,
      maximumInspectorWidth: maximumInspectorWidth,
      sidebarTopSafeAreaInset: sidebarTopSafeAreaInset,
      toolbarBackdrop: toolbarBackdrop
    )
    controller.setInspectorOnly(showsOnlyInspector, pinned: pinsInspector)
    return controller
  }

  func updateNSViewController(_ controller: Controller, context: Context) {
    controller.dividerDragChanged = onDividerDragChange
    context.coordinator.update(
      isSidebarPresented: $isSidebarPresented,
      isInspectorPresented: isInspectorPresented,
      onContentLeadingEdgeChange: onContentLeadingEdgeChange,
      onSidebarWidthChange: onSidebarWidthChange,
      onInspectorWidthChange: onInspectorWidthChange,
      onSidebarTransitionCompleted: onSidebarTransitionCompleted,
      onInspectorTransitionCompleted: onInspectorTransitionCompleted
    )
    // The split is pinned throughout a compact window animation. Replacing
    // all three SwiftUI roots on each window resize defeats that pin.
    let moving = pinsInspector && !showsOnlyInspector
    defer { context.coordinator.isResizingToWindowMode = moving }
    if moving && context.coordinator.isResizingToWindowMode { return }
    controller.updateContent(
      sidebar: sidebar,
      content: content,
      inspector: inspector,
      toolbarBackdrop: toolbarBackdrop
    )
    controller.setInspectorOnly(showsOnlyInspector, pinned: pinsInspector)
    controller.updateThicknesses(
      sidebarWidth: sidebarWidth,
      minimumSidebarWidth: minimumSidebarWidth,
      maximumSidebarWidth: maximumSidebarWidth,
      minimumContentWidth: minimumContentWidth,
      inspectorWidth: inspectorWidth,
      minimumInspectorWidth: minimumInspectorWidth,
      maximumInspectorWidth: maximumInspectorWidth
    )
    controller.setSidebarPresented(isSidebarPresented)
    if let isInspectorPresented {
      controller.setInspectorPresented(isInspectorPresented.wrappedValue)
    }
  }

  final class Coordinator {
    var isResizingToWindowMode = false
    private var isSidebarPresented: Binding<Bool>
    private var isInspectorPresented: Binding<Bool>?
    private var onContentLeadingEdgeChange: (CGFloat) -> Void
    private var onSidebarWidthChange: (CGFloat) -> Void
    private var onInspectorWidthChange: (CGFloat) -> Void
    private var onSidebarTransitionCompleted: () -> Void
    private var onInspectorTransitionCompleted: () -> Void

    init(
      isSidebarPresented: Binding<Bool>,
      isInspectorPresented: Binding<Bool>?,
      onContentLeadingEdgeChange: @escaping (CGFloat) -> Void,
      onSidebarWidthChange: @escaping (CGFloat) -> Void,
      onInspectorWidthChange: @escaping (CGFloat) -> Void,
      onSidebarTransitionCompleted: @escaping () -> Void,
      onInspectorTransitionCompleted: @escaping () -> Void
    ) {
      self.isSidebarPresented = isSidebarPresented
      self.isInspectorPresented = isInspectorPresented
      self.onContentLeadingEdgeChange = onContentLeadingEdgeChange
      self.onSidebarWidthChange = onSidebarWidthChange
      self.onInspectorWidthChange = onInspectorWidthChange
      self.onSidebarTransitionCompleted = onSidebarTransitionCompleted
      self.onInspectorTransitionCompleted = onInspectorTransitionCompleted
    }

    func update(
      isSidebarPresented: Binding<Bool>,
      isInspectorPresented: Binding<Bool>?,
      onContentLeadingEdgeChange: @escaping (CGFloat) -> Void,
      onSidebarWidthChange: @escaping (CGFloat) -> Void,
      onInspectorWidthChange: @escaping (CGFloat) -> Void,
      onSidebarTransitionCompleted: @escaping () -> Void,
      onInspectorTransitionCompleted: @escaping () -> Void
    ) {
      self.isSidebarPresented = isSidebarPresented
      self.isInspectorPresented = isInspectorPresented
      self.onContentLeadingEdgeChange = onContentLeadingEdgeChange
      self.onSidebarWidthChange = onSidebarWidthChange
      self.onInspectorWidthChange = onInspectorWidthChange
      self.onSidebarTransitionCompleted = onSidebarTransitionCompleted
      self.onInspectorTransitionCompleted = onInspectorTransitionCompleted
    }

    func receive(_ geometry: Controller.Geometry) {
      let sidebarPresented = !geometry.isSidebarCollapsed
      let inspectorPresented = !geometry.isInspectorCollapsed
      if isSidebarPresented.wrappedValue != sidebarPresented {
        isSidebarPresented.wrappedValue = sidebarPresented
      }
      if let isInspectorPresented,
        isInspectorPresented.wrappedValue != inspectorPresented
      {
        isInspectorPresented.wrappedValue = inspectorPresented
      }
      if let sidebarWidth = geometry.sidebarWidth, sidebarWidth > 0 {
        onSidebarWidthChange(sidebarWidth)
      }
      if let inspectorWidth = geometry.inspectorWidth, inspectorWidth > 0 {
        onInspectorWidthChange(inspectorWidth)
      }
    }

    func receiveContentLeadingEdge(_ contentLeadingEdge: CGFloat) {
      onContentLeadingEdgeChange(contentLeadingEdge)
    }

    func sidebarTransitionDidComplete() {
      onSidebarTransitionCompleted()
    }

    func inspectorTransitionDidComplete() {
      onInspectorTransitionCompleted()
    }
  }

  final class Controller: NSSplitViewController {
    struct Geometry: Equatable {
      let contentLeadingEdge: CGFloat
      let sidebarWidth: CGFloat?
      let inspectorWidth: CGFloat?
      let isSidebarCollapsed: Bool
      let isInspectorCollapsed: Bool
    }

    var dividerDragChanged: ((Bool) -> Void)?
    private var lastReportedGeometry: Geometry?
    var geometryDidChange: ((Geometry) -> Void)?
    var contentLeadingEdgeDidChange: ((CGFloat) -> Void)?
    var sidebarTransitionDidComplete: (() -> Void)?
    var inspectorTransitionDidComplete: (() -> Void)?

    private var sidebarPane: TranslatingPaneController?
    private let contentPane = ContentPaneController()
    private var inspectorPane: TranslatingPaneController?
    private var sidebarItem: NSSplitViewItem?
    private var contentItem: NSSplitViewItem?
    private var inspectorItem: NSSplitViewItem?
    private var requestedSidebarWidth: CGFloat = 0
    private var requestedInspectorWidth: CGFloat?
    private var minimumSidebarWidth: CGFloat = 0
    private var minimumInspectorWidth: CGFloat?
    private var sidebarIsPresented = true
    private var inspectorIsPresented = false
    private var appliesInitialDividerPositions = true
    private var pinsInspector = false
    private var isAnimatingSidebar = false
    private var isAnimatingInspector = false
    private var sidebarAnimation: SidebarDisplayLinkAnimation?
    private var inspectorAnimation: SidebarDisplayLinkAnimation?
    private var toolbarBackdrop: ToolbarBackdrop?
    private var toolbarBackdropHeight: CGFloat = 0
    private var toolbarBackdropHost: PassthroughHostingView?

    override func loadView() {
      let container = NSView(frame: .zero)
      container.wantsLayer = true
      let splitView = BorderlessSplitView(frame: container.bounds)
      splitView.isVertical = true
      splitView.dividerStyle = .thin
      splitView.wantsLayer = true
      splitView.autoresizingMask = [.width, .height]
      self.splitView = splitView
      splitView.dividerDragWillBegin = { [weak self] in
        self?.beginDividerDrag()
      }
      splitView.dividerDragDidEnd = { [weak self] in
        self?.finishDividerDrag()
      }
      splitView.liveResizeEnded = { [weak self] in self?.reportGeometry() }
      container.addSubview(splitView)
      view = container
    }

    func install(
      sidebar: AnyView,
      content: AnyView,
      inspector: AnyView?,
      isSidebarPresented: Bool,
      isInspectorPresented: Bool,
      sidebarWidth: CGFloat,
      minimumSidebarWidth: CGFloat,
      maximumSidebarWidth: CGFloat,
      minimumContentWidth: CGFloat,
      inspectorWidth: CGFloat?,
      minimumInspectorWidth: CGFloat?,
      maximumInspectorWidth: CGFloat?,
      sidebarTopSafeAreaInset: CGFloat,
      toolbarBackdrop: ToolbarBackdrop?
    ) {
      let sidebarPane = TranslatingPaneController(
        edge: .leading,
        topSafeAreaInset: sidebarTopSafeAreaInset
      )
      sidebarPane.rootView = sidebar
      // Restore collapsed panes at their normal internal width so their
      // controls are already laid out on the very first opening frame.
      sidebarPane.usesVisibilityTranslation = !isSidebarPresented
      contentPane.rootView = content
      self.toolbarBackdrop = toolbarBackdrop
      toolbarBackdropHeight = sidebarTopSafeAreaInset
      installOrUpdateToolbarBackdrop()
      sidebarPane.preferredWidth = sidebarWidth
      sidebarPane.view.frame.size.width = sidebarWidth
      contentPane.view.frame.size.width = minimumContentWidth

      // Keep the sidebar mounted even at zero width. A native collapsed item
      // is removed from drawing, which makes the center pane uncover a static
      // background instead of letting the navigator itself travel on-screen.
      let sidebarItem = NSSplitViewItem(viewController: sidebarPane)
      sidebarItem.canCollapse = false
      sidebarItem.minimumThickness = 0
      sidebarItem.maximumThickness = maximumSidebarWidth
      addSplitViewItem(sidebarItem)
      self.sidebarPane = sidebarPane
      self.sidebarItem = sidebarItem

      let contentItem = NSSplitViewItem(viewController: contentPane)
      contentItem.canCollapse = false
      // Let the center absorb window size changes without resisting divider drags.
      contentItem.holdingPriority = NSLayoutConstraint.Priority(249)
      contentItem.minimumThickness = minimumContentWidth
      addSplitViewItem(contentItem)
      self.contentItem = contentItem

      if let inspector, let inspectorWidth {
        let pane = TranslatingPaneController(
          edge: .trailing,
          topSafeAreaInset: sidebarTopSafeAreaInset
        )
        pane.rootView = inspector
        pane.usesVisibilityTranslation = !isInspectorPresented
        pane.preferredWidth = inspectorWidth
        pane.view.frame.size.width = inspectorWidth
        // The system `.inspector` behavior retains a private ten-point rail
        // even when minimumThickness is zero. Keira owns this pane's right-edge
        // geometry and animation, so use a regular item that can reach true zero.
        let item = NSSplitViewItem(viewController: pane)
        // Like Xcode's inspector, keep the pane mounted at zero width. Native
        // `isCollapsed` removes/contracts its content in place, which reads as
        // a wipe. Moving this divider instead lets the full inspector sheet
        // travel through the window's trailing clip.
        item.canCollapse = false
        item.minimumThickness = 0
        item.maximumThickness = maximumInspectorWidth ?? inspectorWidth
        addSplitViewItem(item)
        inspectorPane = pane
        inspectorItem = item
      }

      requestedSidebarWidth = sidebarWidth
      requestedInspectorWidth = inspectorWidth
      self.minimumSidebarWidth = minimumSidebarWidth
      self.minimumInspectorWidth = minimumInspectorWidth
      sidebarIsPresented = isSidebarPresented
      inspectorIsPresented = isInspectorPresented
      updatePaneMinimumThicknesses()
    }

    func updateContent(
      sidebar: AnyView,
      content: AnyView,
      inspector: AnyView?,
      toolbarBackdrop: ToolbarBackdrop?
    ) {
      sidebarPane?.rootView = sidebar
      contentPane.rootView = content
      if let inspector, let inspectorPane {
        inspectorPane.rootView = inspector
      }
      self.toolbarBackdrop = toolbarBackdrop
      installOrUpdateToolbarBackdrop()
    }

    // Hide the hosts, not the NSSplitViewItems. AppKit then leaves the
    // offscreen dividers in place without exposing those controls to Tab,
    // VoiceOver or the grid keyboard monitor in compact mode.
    func setInspectorOnly(_ compact: Bool, pinned: Bool) {
      pinsInspector = pinned
      sidebarPane?.setContentHidden(compact)
      contentPane.setContentHidden(compact)
    }

    func updateThicknesses(
      sidebarWidth: CGFloat,
      minimumSidebarWidth: CGFloat,
      maximumSidebarWidth: CGFloat,
      minimumContentWidth: CGFloat,
      inspectorWidth: CGFloat?,
      minimumInspectorWidth: CGFloat?,
      maximumInspectorWidth: CGFloat?
    ) {
      sidebarItem?.maximumThickness = maximumSidebarWidth
      self.minimumSidebarWidth = minimumSidebarWidth
      self.minimumInspectorWidth = minimumInspectorWidth
      sidebarPane?.preferredWidth = sidebarWidth
      contentItem?.minimumThickness = minimumContentWidth
      if let inspectorItem, let inspectorWidth {
        let maximum = maximumInspectorWidth ?? inspectorWidth
        if inspectorItem.minimumThickness > maximum {
          inspectorItem.minimumThickness = maximum
        }
        inspectorItem.maximumThickness = maximum
        inspectorPane?.preferredWidth = inspectorWidth
      }
      updatePaneMinimumThicknesses()

      if abs(requestedSidebarWidth - sidebarWidth) > 0.5 {
        requestedSidebarWidth = sidebarWidth
        if sidebarIsPresented, splitView.subviews.count > 1 {
          splitView.setPosition(sidebarWidth, ofDividerAt: 0)
        }
      }
      if let inspectorWidth,
        abs((requestedInspectorWidth ?? inspectorWidth) - inspectorWidth) > 0.5
      {
        requestedInspectorWidth = inspectorWidth
        if inspectorIsPresented, splitView.subviews.count > 2 {
          splitView.setPosition(
            max(0, splitView.bounds.width - inspectorWidth),
            ofDividerAt: 1
          )
        }
      }
    }

    func setSidebarPresented(_ isPresented: Bool) {
      guard sidebarIsPresented != isPresented, !isAnimatingSidebar else { return }
      sidebarIsPresented = isPresented
      isAnimatingSidebar = true
      updatePaneMinimumThicknesses()
      // Visibility changes keep the expanded sidebar intact and translate it
      // beneath the window edge. Divider resizing uses the default reflowing
      // mode instead, so controls never slide out of their own pane.
      sidebarPane?.usesVisibilityTranslation = true
      splitView.layoutSubtreeIfNeeded()
      let currentPosition = splitView.convert(
        contentPane.view.bounds,
        from: contentPane.view
      ).minX
      let animation = SidebarDisplayLinkAnimation(
        view: splitView,
        duration: LibraryShellMetrics.paneVisibilityTransitionDuration,
        startPosition: currentPosition,
        endPosition: isPresented ? requestedSidebarWidth : 0
      ) { [weak self] position in
        self?.splitView.setPosition(position, ofDividerAt: 0)
      } completion: { [weak self] in
        self?.finishSidebarTransition()
      }
      sidebarAnimation = animation
      animation.start()
    }

    func setInspectorPresented(_ isPresented: Bool) {
      guard inspectorItem != nil,
        inspectorIsPresented != isPresented,
        !isAnimatingInspector,
        let requestedInspectorWidth,
        let inspectorPane
      else { return }
      inspectorIsPresented = isPresented
      isAnimatingInspector = true
      if pinsInspector {
        finishInspectorTransition()
        return
      }
      updatePaneMinimumThicknesses()
      inspectorPane.usesVisibilityTranslation = true
      splitView.layoutSubtreeIfNeeded()
      // The window can grow from the trailing edge during the same
      // transition. Animate thickness, never a stale absolute x position.
      let currentWidth = inspectorPane.view.frame.width
      let animation = SidebarDisplayLinkAnimation(
        view: splitView,
        duration: LibraryShellMetrics.paneVisibilityTransitionDuration,
        startPosition: currentWidth,
        endPosition: isPresented ? requestedInspectorWidth : 0
      ) { [weak self] width in
        guard let self else { return }
        splitView.setPosition(max(0, splitView.bounds.width - width), ofDividerAt: 1)
      } completion: { [weak self] in
        self?.finishInspectorTransition()
      }
      inspectorAnimation = animation
      animation.start()
    }

    override func viewDidLayout() {
      super.viewDidLayout()
      applyInitialDividerPositionsIfNeeded()
      reportGeometry()
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
      super.splitViewDidResizeSubviews(notification)
      if (splitView as? BorderlessSplitView)?.isDraggingDivider == true {
        synchronizePresentationStateWithDividerGeometry()
      }
      reportGeometry()
    }

    override func splitView(
      _ splitView: NSSplitView,
      constrainSplitPosition proposedPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
      if dividerIndex == 0, !isAnimatingSidebar {
        return PaneResizePolicy.resolvedExtent(
          proposedExtent: proposedPosition,
          minimumExtent: minimumSidebarWidth
        )
      }
      if dividerIndex == 1, !isAnimatingInspector,
        let minimumInspectorWidth
      {
        let proposedExtent = max(0, splitView.bounds.width - proposedPosition)
        let resolvedExtent = PaneResizePolicy.resolvedExtent(
          proposedExtent: proposedExtent,
          minimumExtent: minimumInspectorWidth
        )
        return splitView.bounds.width - resolvedExtent
      }
      return proposedPosition
    }

    private func applyInitialDividerPositionsIfNeeded() {
      guard appliesInitialDividerPositions, splitView.bounds.width > 0 else { return }
      appliesInitialDividerPositions = false
      splitView.setPosition(
        sidebarIsPresented ? requestedSidebarWidth : 0,
        ofDividerAt: 0
      )
      if let requestedInspectorWidth, splitView.subviews.count > 2 {
        splitView.setPosition(
          inspectorIsPresented
            ? max(0, splitView.bounds.width - requestedInspectorWidth)
            : splitView.bounds.width,
          ofDividerAt: 1
        )
      }
    }

    private func finishSidebarTransition() {
      sidebarAnimation?.invalidate()
      sidebarAnimation = nil
      isAnimatingSidebar = false
      splitView.setPosition(
        sidebarIsPresented ? requestedSidebarWidth : 0,
        ofDividerAt: 0
      )
      updatePaneMinimumThicknesses()
      sidebarPane?.usesVisibilityTranslation = !sidebarIsPresented
      sidebarPane?.view.layoutSubtreeIfNeeded()
      reportGeometry()
      sidebarTransitionDidComplete?()
    }

    private func finishInspectorTransition() {
      inspectorAnimation?.invalidate()
      inspectorAnimation = nil
      isAnimatingInspector = false
      if let requestedInspectorWidth, splitView.subviews.count > 2 {
        splitView.setPosition(
          inspectorIsPresented
            ? max(0, splitView.bounds.width - requestedInspectorWidth)
            : splitView.bounds.width,
          ofDividerAt: 1
        )
      }
      updatePaneMinimumThicknesses()
      inspectorPane?.usesVisibilityTranslation = !inspectorIsPresented
      inspectorPane?.view.layoutSubtreeIfNeeded()
      reportGeometry()
      inspectorTransitionDidComplete?()
    }

    private func beginDividerDrag() {
      sidebarPane?.usesVisibilityTranslation = false
      inspectorPane?.usesVisibilityTranslation = false
      dividerDragChanged?(true)
      // A real divider drag may intentionally snap a pane all the way closed.
      // Relax the item floors only for that interaction; ordinary window
      // resizing must continue to preserve every presented pane's viewport.
      sidebarItem?.minimumThickness = 0
      inspectorItem?.minimumThickness = 0
    }

    private func finishDividerDrag() {
      defer { dividerDragChanged?(false) }
      synchronizePresentationStateWithDividerGeometry()
      updatePaneMinimumThicknesses()
      reportGeometry()
    }

    private func updatePaneMinimumThicknesses() {
      let isDraggingDivider =
        (splitView as? BorderlessSplitView)?.isDraggingDivider == true
      sidebarItem?.minimumThickness =
        sidebarIsPresented && !isAnimatingSidebar && !isDraggingDivider
        ? minimumSidebarWidth
        : 0
      inspectorItem?.minimumThickness =
        inspectorIsPresented && !isAnimatingInspector && !isDraggingDivider
        ? (minimumInspectorWidth ?? 0)
        : 0
    }

    private func synchronizePresentationStateWithDividerGeometry() {
      if !isAnimatingSidebar, let sidebarPane {
        sidebarIsPresented = sidebarPane.view.frame.width > 0.5
      }
      if !isAnimatingInspector, let inspectorPane {
        inspectorIsPresented = inspectorPane.view.frame.width > 0.5
      }
    }

    private func reportGeometry() {
      guard isViewLoaded else { return }
      let contentLeadingEdge = splitView.convert(
        contentPane.view.bounds,
        from: contentPane.view
      ).minX
      layoutToolbarBackdrop(leadingEdge: contentLeadingEdge)
      // The AppKit titlebar accessory must move in this exact divider-layout
      // pass. SwiftUI state publication below is intentionally allowed to be
      // asynchronous, but visible chrome must never trail the pane boundary.
      contentLeadingEdgeDidChange?(contentLeadingEdge)
      // Keep moving the native accessory, but publish only the settled
      // divider widths to SceneStorage and the three SwiftUI hosting roots.
      if isAnimatingSidebar || isAnimatingInspector { return }
      if let native = splitView as? BorderlessSplitView,
        native.isDraggingDivider || native.isTrackingWindowResize { return }
      let sidebarWidth = sidebarIsPresented
        ? sidebarPane?.view.frame.width
        : nil
      // Never publish a transient viewport width. Doing so would replace the
      // stored full inspector width and make SwiftUI fight the display-link
      // divider animation on its next representable update.
      let inspectorWidth = inspectorIsPresented && !isAnimatingInspector
        ? inspectorPane?.view.frame.width
        : nil
      let geometry = Geometry(
        contentLeadingEdge: contentLeadingEdge,
        sidebarWidth: sidebarWidth,
        inspectorWidth: inspectorWidth,
        isSidebarCollapsed: !sidebarIsPresented,
        isInspectorCollapsed: !inspectorIsPresented
      )
      guard geometry != lastReportedGeometry, let geometryDidChange else { return }
      lastReportedGeometry = geometry
      geometryDidChange(geometry)
    }

    var toolbarBackdropFrame: CGRect? {
      toolbarBackdropHost?.frame
    }

    var inspectorHostedFrame: CGRect? {
      guard let inspectorPane else { return nil }
      return splitView.convert(inspectorPane.hostedFrame, from: inspectorPane.view)
    }

    private func installOrUpdateToolbarBackdrop() {
      guard isViewLoaded else { return }
      guard let toolbarBackdrop else {
        toolbarBackdropHost?.removeFromSuperview()
        toolbarBackdropHost = nil
        return
      }
      if toolbarBackdropHost?.style != toolbarBackdrop {
        toolbarBackdropHost?.removeFromSuperview()
        let host = PassthroughHostingView.make(style: toolbarBackdrop)
        view.addSubview(host, positioned: .above, relativeTo: splitView)
        toolbarBackdropHost = host
      }
      layoutToolbarBackdrop(leadingEdge: splitView.convert(
        contentPane.view.bounds, from: contentPane.view
      ).minX)
    }

    private func layoutToolbarBackdrop(leadingEdge: CGFloat) {
      guard let toolbarBackdropHost, isViewLoaded else { return }
      let height = min(toolbarBackdropHeight, view.bounds.height)
      let target = CGRect(
        x: leadingEdge,
        y: view.isFlipped ? 0 : max(0, view.bounds.height - height),
        width: max(0, view.bounds.width - leadingEdge),
        height: height
      )
      guard target != toolbarBackdropHost.frame else {
        toolbarBackdropHost.updateSamplingRegion()
        return
      }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      toolbarBackdropHost.frame = target
      toolbarBackdropHost.updateSamplingRegion()
      CATransaction.commit()
    }

  }

  /// Owns the center SwiftUI content without exposing the framework-managed
  /// hosting view as the split item controller itself.
  final class ContentPaneController: NSViewController {
    private let host = NSHostingController(rootView: AnyView(EmptyView()))

    func setContentHidden(_ hidden: Bool) {
      if host.view.isHidden != hidden { host.view.isHidden = hidden }
    }

    var rootView: AnyView {
      get { host.rootView }
      set { host.rootView = newValue }
    }

    override func loadView() {
      let container = NSView(frame: .zero)
      container.wantsLayer = true
      view = container

      addChild(host)
      container.addSubview(host.view)
    }

    override func viewDidLayout() {
      super.viewDidLayout()
      host.view.frame = view.bounds
    }
  }

  struct SidebarAnimationFrame: Equatable {
    let linearProgress: CGFloat
    let easedProgress: CGFloat
    let dividerPosition: CGFloat
    let sidebarContentOriginX: CGFloat

    static func make(
      elapsed: TimeInterval,
      duration: TimeInterval,
      startPosition: CGFloat,
      endPosition: CGFloat,
      sidebarContentWidth: CGFloat
    ) -> Self {
      let linearProgress = CGFloat(min(max(elapsed / max(duration, .ulpOfOne), 0), 1))
      // Smoothstep gives both ends zero velocity without the coarse sampling
      // and run-loop drift of NSAnimation's fixed-rate easeInOut curve.
      let easedProgress = linearProgress * linearProgress * (3 - (2 * linearProgress))
      let dividerPosition = startPosition
        + ((endPosition - startPosition) * easedProgress)
      return Self(
        linearProgress: linearProgress,
        easedProgress: easedProgress,
        dividerPosition: dividerPosition,
        sidebarContentOriginX: dividerPosition - sidebarContentWidth
      )
    }
  }

  struct PaneResizePolicy {
    static func resolvedExtent(
      proposedExtent: CGFloat,
      minimumExtent: CGFloat
    ) -> CGFloat {
      let proposedExtent = max(0, proposedExtent)
      guard minimumExtent > 0, proposedExtent < minimumExtent else {
        return proposedExtent
      }
      return proposedExtent <= minimumExtent / 2 ? 0 : minimumExtent
    }
  }

  /// Drives split geometry from the window's actual display cadence. Unlike
  /// NSAnimation's timer, this produces one divider/content translation for
  /// each frame the compositor is about to display, including ProMotion rates.
  @MainActor
  final class SidebarDisplayLinkAnimation: NSObject {
    private weak var view: NSView?
    private let duration: TimeInterval
    let startPosition: CGFloat
    let endPosition: CGFloat
    private let timing: ((CGFloat) -> CGFloat)?
    private let applyPosition: (CGFloat) -> Void
    private let completion: () -> Void
    private var displayLink: CADisplayLink?
    private var startTimestamp: CFTimeInterval?
    private var elapsed: CFTimeInterval = 0
    private var lastTimestamp: CFTimeInterval?

    init(
      view: NSView,
      duration: TimeInterval,
      startPosition: CGFloat,
      endPosition: CGFloat,
      timing: ((CGFloat) -> CGFloat)? = nil,
      applyPosition: @escaping (CGFloat) -> Void,
      completion: @escaping () -> Void
    ) {
      self.view = view
      self.duration = duration
      self.startPosition = startPosition
      self.endPosition = endPosition
      self.timing = timing
      self.applyPosition = applyPosition
      self.completion = completion
      super.init()
    }

    func start() {
      guard displayLink == nil, let view else { return }
      guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        abs(endPosition - startPosition) > 0.5 else {
        completion()
        return
      }
      let displayLink = view.displayLink(
        target: self,
        selector: #selector(displayLinkDidFire(_:))
      )
      self.displayLink = displayLink
      displayLink.add(to: .main, forMode: .common)
    }

    func invalidate() {
      displayLink?.invalidate()
      displayLink = nil
      startTimestamp = nil
      lastTimestamp = nil
      elapsed = 0
    }

    @objc private func displayLinkDidFire(_ displayLink: CADisplayLink) {
      // Preparing SwiftUI hosts may take longer than one refresh. Start
      // from the first available display interval to avoid skipping frames.
      if startTimestamp == nil { startTimestamp = displayLink.timestamp }
      guard let startTimestamp else { return }
      // After an expensive first layout, avoid consuming the entire
      // animation in one tick. Bound the extra time for slow displays.
      let now = displayLink.targetTimestamp
      let delta = max(0, now - (lastTimestamp ?? startTimestamp))
      lastTimestamp = now
      elapsed = max(elapsed + min(delta, 1.0 / 30), now - startTimestamp - 0.10)
      let frame = SidebarAnimationFrame.make(
        elapsed: elapsed,
        duration: duration,
        startPosition: startPosition,
        endPosition: endPosition,
        sidebarContentWidth: max(startPosition, endPosition)
      )
      if frame.linearProgress >= 1 {
        invalidate()
        completion() // The completion sets the exact final divider once.
      } else {
        if let timing {
          applyPosition(startPosition + (endPosition - startPosition) * timing(frame.linearProgress))
        } else {
          applyPosition(frame.dividerPosition)
        }
      }
    }
  }

  /// Keeps pane content at its expanded width while the native split item
  /// changes the visible viewport. The leading pane therefore travels left
  /// beneath the window edge during collapse instead of reflowing in place;
  /// the trailing pane mirrors that behavior against the right window edge.
  final class TranslatingPaneController: NSViewController {
    enum Edge {
      case leading
      case trailing
    }

    private let topSafeAreaInset: CGFloat
    private let host = NSHostingController(rootView: AnyView(EmptyView()))
    private let clippingView: TranslatingClipView

    func setContentHidden(_ hidden: Bool) {
      if host.view.isHidden != hidden { host.view.isHidden = hidden }
    }

    var rootView: AnyView {
      get { host.rootView }
      set { host.rootView = newValue }
    }

    var preferredWidth: CGFloat {
      get { clippingView.preferredWidth }
      set { clippingView.preferredWidth = newValue }
    }

    /// Visibility transitions preserve the pane's expanded layout and slide
    /// it through the clip. Interactive divider resizing leaves this disabled
    /// so SwiftUI receives the live pane width and reflows in place.
    var usesVisibilityTranslation: Bool {
      get { clippingView.usesVisibilityTranslation }
      set { clippingView.usesVisibilityTranslation = newValue }
    }

    init(edge: Edge, topSafeAreaInset: CGFloat = 0) {
      self.topSafeAreaInset = topSafeAreaInset
      clippingView = TranslatingClipView(edge: edge)
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
      clippingView.hostedView = host.view
      // On modern macOS the list applies blur directly to moving rows.
      // Layering a masked header over it mixes sharp and blurred text.
      if #unavailable(macOS 26), clippingView.edge == .leading, topSafeAreaInset > 0 {
        // Sample the list in this window, keeping the desktop material
        // below it. The fade is clipped to the moving pane, outside SwiftUI.
        let fade = SidebarScrollFade()
        fade.translatesAutoresizingMaskIntoConstraints = false
        clippingView.addSubview(fade)
        NSLayoutConstraint.activate([
          fade.topAnchor.constraint(equalTo: clippingView.topAnchor),
          fade.leadingAnchor.constraint(equalTo: clippingView.leadingAnchor),
          fade.trailingAnchor.constraint(equalTo: clippingView.trailingAnchor),
          fade.heightAnchor.constraint(equalToConstant: topSafeAreaInset)
        ])
      }
      host.view.additionalSafeAreaInsets = NSEdgeInsets(
        top: topSafeAreaInset,
        left: 0,
        bottom: 0,
        right: 0
      )
      view = clippingView
      addChild(host)
    }

    override func viewDidLayout() {
      super.viewDidLayout()
      // NSHostingView already inherits the titlebar safe area once attached
      // to a full-size-content window. Add only the missing portion so the
      // pane background reaches the top without double-insetting its rows.
      let inheritedTopInset = max(
        0,
        host.view.safeAreaInsets.top - host.view.additionalSafeAreaInsets.top
      )
      let requiredAdditionalInset = max(0, topSafeAreaInset - inheritedTopInset)
      if abs(host.view.additionalSafeAreaInsets.top - requiredAdditionalInset) > 0.5 {
        host.view.additionalSafeAreaInsets = NSEdgeInsets(
          top: requiredAdditionalInset,
          left: 0,
          bottom: 0,
          right: 0
        )
      }
    }

    var hostedFrame: CGRect {
      host.view.frame
    }

    var hostedAdditionalSafeAreaInsets: NSEdgeInsets {
      host.view.additionalSafeAreaInsets
    }

  }

  final class SidebarScrollFade: NSVisualEffectView {
    private let gradient = CAGradientLayer()

    init() {
      super.init(frame: .zero)
      material = .headerView
      blendingMode = .withinWindow
      state = .followsWindowActiveState
      setAccessibilityElement(false)
      wantsLayer = true
      // Keep the list softly visible below the traffic lights. Taper across
      // the lower half of the titlebar instead of cutting through one row.
      gradient.colors = [1.0, 1.0, 0.94, 0.78, 0.36, 0.0].map {
        NSColor.black.withAlphaComponent($0).cgColor
      }
      gradient.locations = [0, 0.46, 0.60, 0.73, 0.86, 1]
      gradient.startPoint = CGPoint(x: 0.5, y: isFlipped ? 0 : 1)
      gradient.endPoint = CGPoint(x: 0.5, y: isFlipped ? 1 : 0)
      layer?.mask = gradient
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
      super.layout()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      gradient.frame = bounds
      CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  final class TranslatingClipView: NSView {
    let edge: TranslatingPaneController.Edge
    weak var hostedView: NSView? {
      didSet {
        oldValue?.removeFromSuperview()
        if let hostedView {
          addSubview(hostedView)
        }
        needsLayout = true
      }
    }
    var preferredWidth: CGFloat = 0 {
      didSet { if oldValue != preferredWidth { needsLayout = true } }
    }
    var usesVisibilityTranslation = false {
      didSet { needsLayout = true }
    }

    init(edge: TranslatingPaneController.Edge) {
      self.edge = edge
      super.init(frame: .zero)
      wantsLayer = true
      layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
      super.layout()
      guard let hostedView else { return }
      let contentWidth = usesVisibilityTranslation
        ? max(preferredWidth, bounds.width)
        : bounds.width
      let originX: CGFloat
      switch edge {
      case .leading:
        originX = bounds.width - contentWidth
      case .trailing:
        originX = 0
      }
      hostedView.frame = CGRect(
        x: originX,
        y: 0,
        width: contentWidth,
        height: bounds.height
      )
    }
  }

  enum ToolbarBackdrop { case diffuse, material }

  /// Draws the shared toolbar surface above every split pane while allowing
  /// the titlebar controls and pane content beneath it to receive all events.
  final class PassthroughHostingView: NSHostingView<AnyView> {
    private(set) var style: ToolbarBackdrop = .material
    private var samplingRegion: CGRect?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateSamplingRegion()
    }

    func updateSamplingRegion() {
      guard style == .diffuse, let layer, layer.backgroundFilters != nil, !bounds.isEmpty else { return }
      // Backdrop filters sample in window coordinates. Clipping the output
      // alone still lets the blur pull in tiles just below the titlebar.
      let region = convert(bounds, to: nil)
      guard region != samplingRegion else { return }
      samplingRegion = region
      layer.setValue(CIVector(cgRect: region), forKeyPath: "backgroundFilters.toolbarRegion.inputRectangle")
    }

    static func make(style: ToolbarBackdrop) -> PassthroughHostingView {
      let host = PassthroughHostingView(rootView: AnyView(Color.clear.toolbarBottomSeparator()))
      host.style = style
      host.sizingOptions = []
      host.safeAreaRegions = []
      host.wantsLayer = true
      host.layer?.masksToBounds = true

      // A single blur across the cropped strip blends adjacent tiles from
      // both sibling panes without a separate horizontal filter.
      if style == .diffuse, let layer = host.layer,
        let crop = CIFilter(name: "CICrop"),
        let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 32]),
        let color = CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: 1.32])
      {
        // Crop instead of repeating the bottom pixel as a tile enters.
        // Preserve transparency where the window material shows through.
        crop.name = "toolbarRegion"
        layer.backgroundFilters = [crop, blur, color]
      } else {
        host.rootView = AnyView(KeiraToolbarMaterial().toolbarBottomSeparator().ignoresSafeArea().accessibilityHidden(true))
      }
      return host
    }

    override func isAccessibilityElement() -> Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// Removes the divider slot as well as its paint so adjacent pane materials
  /// meet directly instead of exposing a dark one-pixel backing strip.
  final class BorderlessSplitView: NSSplitView {
    private(set) var isTrackingWindowResize = false
    var liveResizeEnded: (() -> Void)?

    override func viewWillStartLiveResize() {
      isTrackingWindowResize = true
      super.viewWillStartLiveResize()
    }

    override func viewDidEndLiveResize() {
      super.viewDidEndLiveResize()
      isTrackingWindowResize = false
      liveResizeEnded?()
    }

    private(set) var isDraggingDivider = false
    var dividerDragWillBegin: (() -> Void)?
    var dividerDragDidEnd: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
      isDraggingDivider = true
      dividerDragWillBegin?()
      super.mouseDown(with: event)
      isDraggingDivider = false
      dividerDragDidEnd?()
    }

    override var dividerColor: NSColor { .clear }
    override var dividerThickness: CGFloat { 0 }

    override func drawDivider(in rect: NSRect) {
      // NSSplitView may still ask its private divider view to draw when the
      // reported thickness is zero. Intentionally leave that rect unpainted.
    }
  }
}
