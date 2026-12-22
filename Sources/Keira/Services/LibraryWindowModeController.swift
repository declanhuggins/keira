import AppKit
import SwiftUI

/// Keeps the sidebar material continuous through the native unified toolbar.
struct LibraryWindowChromeReporter: NSViewRepresentable {
  func makeNSView(context: Context) -> ReportingView {
    ReportingView(frame: .zero)
  }

  func updateNSView(_ nsView: ReportingView, context: Context) {}

  final class ReportingView: NSView {
    private struct NativeChromeBaseline {
      let titleVisibility: NSWindow.TitleVisibility
    }

    private var nativeBaseline: NativeChromeBaseline?
    private var updateGeneration = UUID()

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      if let window {
        NotificationCenter.default.addObserver(
          self,
          selector: #selector(windowChromeMayHaveChanged),
          name: NSWindow.didBecomeKeyNotification,
          object: window
        )
        NotificationCenter.default.addObserver(
          self,
          selector: #selector(windowChromeMayHaveChanged),
          name: NSWindow.didUpdateNotification,
          object: window
        )
      }
      scheduleUpdate()
    }

    @objc private func windowChromeMayHaveChanged() {
      // Scrolling sends didUpdate every frame. Reassigning a style mask, even
      // unchanged, causes AppKit to revalidate the Settings zoom button.
      if let window, let nativeBaseline,
         window.titlebarAppearsTransparent, window.styleMask.contains(.fullSizeContentView),
         window.toolbarStyle == .unified, window.titleVisibility == nativeBaseline.titleVisibility {
        return
      }
      scheduleUpdate()
    }

    private func scheduleUpdate() {
      updateGeneration = UUID()
      let generation = updateGeneration
      DispatchQueue.main.async { [weak self] in
        guard let self, self.updateGeneration == generation else { return }
        self.applyIfNeeded()
      }
    }

    private func applyIfNeeded() {
      guard let window else { return }
      if !window.collectionBehavior.contains(.fullScreenPrimary) {
        var behavior = window.collectionBehavior
        behavior.subtract([.fullScreenAuxiliary, .fullScreenNone])
        behavior.insert(.fullScreenPrimary)
        window.collectionBehavior = behavior
      }
      if nativeBaseline == nil {
        nativeBaseline = NativeChromeBaseline(
          titleVisibility: window.titleVisibility
        )
      }
      if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
      if !window.styleMask.contains(.fullSizeContentView) {
        window.styleMask.insert(.fullSizeContentView)
      }

      if window.toolbarStyle != .unified {
        window.toolbarStyle = .unified
      }
      if let nativeBaseline, window.titleVisibility != nativeBaseline.titleVisibility {
        window.titleVisibility = nativeBaseline.titleVisibility
      }
    }
  }
}

/// A narrow AppKit bridge for the one window behavior SwiftUI does not expose:
/// shrinking the library window to the compact inspector and restoring its
/// previous frame when the full library returns.
struct LibraryWindowModeReporter: NSViewRepresentable {
  @MainActor @Observable
  final class FullScreenState {
    weak var window: NSWindow?
    var isFullScreen = false
    private var pendingCompact = false

    func exitBeforeCompacting() -> Bool {
      guard let window, window.styleMask.contains(.fullScreen) else { return false }
      if !pendingCompact {
        pendingCompact = true
        window.toggleFullScreen(nil)
      }
      return true
    }

    func didExit() -> Bool {
      isFullScreen = false
      defer { pendingCompact = false }
      return pendingCompact
    }
  }

  var fullScreenState: FullScreenState?
  var onCompactAfterExit: () -> Void = {}
  let isCompact: Bool
  let isSidebarPresented: Bool
  let isInspectorPresented: Bool
  let minimumContentWidth: CGFloat
  let minimumContentHeight: CGFloat
  let maximumContentWidth: CGFloat?
  let compactContentWidth: CGFloat
  let expandedContentWidth: CGFloat
  let onCompactContentWidthChange: (CGFloat) -> Void
  let onModeTransitionCompleted: (Bool) -> Void
  var onLiveResizeChange: (Bool) -> Void = { _ in }

  func makeNSView(context: Context) -> ReportingView {
    let view = ReportingView(
      isCompact: isCompact,
      isSidebarPresented: isSidebarPresented,
      isInspectorPresented: isInspectorPresented,
      minimumContentWidth: minimumContentWidth,
      minimumContentHeight: minimumContentHeight,
      maximumContentWidth: maximumContentWidth,
      compactContentWidth: compactContentWidth,
      expandedContentWidth: expandedContentWidth,
      onCompactContentWidthChange: onCompactContentWidthChange,
      onModeTransitionCompleted: onModeTransitionCompleted
    )
    view.fullScreenState = fullScreenState
    view.onCompactAfterExit = onCompactAfterExit
    view.onLiveResizeChange = onLiveResizeChange
    return view
  }

  func updateNSView(_ nsView: ReportingView, context: Context) {
    nsView.onCompactAfterExit = onCompactAfterExit
    nsView.onLiveResizeChange = onLiveResizeChange
    nsView.onCompactContentWidthChange = onCompactContentWidthChange
    nsView.onModeTransitionCompleted = onModeTransitionCompleted
    nsView.setMode(
      isCompact: isCompact,
      isSidebarPresented: isSidebarPresented,
      isInspectorPresented: isInspectorPresented,
      minimumContentWidth: minimumContentWidth,
      minimumContentHeight: minimumContentHeight,
      maximumContentWidth: maximumContentWidth,
      compactContentWidth: compactContentWidth,
      expandedContentWidth: expandedContentWidth
    )
  }

  final class ReportingView: NSView {
    var onLiveResizeChange: (Bool) -> Void = { _ in }
    weak var fullScreenState: FullScreenState?
    var onCompactAfterExit: () -> Void = {}
    private static let expandedDefaultContentSize = NSSize(width: 1_240, height: 760)
    private static let unconstrainedMaximumContentSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )

    private var isCompact: Bool
    private var isSidebarPresented: Bool
    private var isInspectorPresented: Bool
    private var minimumContentWidth: CGFloat
    private var minimumContentHeight: CGFloat
    private var maximumContentWidth: CGFloat?
    private var compactContentWidth: CGFloat
    private var expandedContentWidth: CGFloat
    private var appliedMode: Bool?
    private var expandedFrame: NSRect?
    private var updateGeneration = UUID()
    private var didSetAccessibilityLabel = false
    private var windowObservers: [NSObjectProtocol] = []
    private weak var constrainedContentView: NSView?
    private var expandedMinimumWidthConstraint: NSLayoutConstraint?
    private var expandedMinimumHeightConstraint: NSLayoutConstraint?
    private var enforcesCompactMaximum = false
    private var isEnforcingWindowConstraints = false
    private var frameAnimation: KeiraNativeSplitView.SidebarDisplayLinkAnimation?
    private var isAnimatingModeTransition = false
    private var isAnimatingPaneGrowth = false
    private var pendingPaneGrowthEdge: LibraryShellMetrics.PanelEdge?
    var onCompactContentWidthChange: (CGFloat) -> Void
    var onModeTransitionCompleted: (Bool) -> Void

    init(
      isCompact: Bool,
      isSidebarPresented: Bool = true,
      isInspectorPresented: Bool = true,
      minimumContentWidth: CGFloat,
      minimumContentHeight: CGFloat,
      maximumContentWidth: CGFloat?,
      compactContentWidth: CGFloat,
      expandedContentWidth: CGFloat,
      onCompactContentWidthChange: @escaping (CGFloat) -> Void,
      onModeTransitionCompleted: @escaping (Bool) -> Void
    ) {
      self.isCompact = isCompact
      self.isSidebarPresented = isSidebarPresented
      self.isInspectorPresented = isInspectorPresented
      self.minimumContentWidth = minimumContentWidth
      self.minimumContentHeight = minimumContentHeight
      self.maximumContentWidth = maximumContentWidth
      self.compactContentWidth = compactContentWidth
      self.expandedContentWidth = expandedContentWidth
      self.onCompactContentWidthChange = onCompactContentWidthChange
      self.onModeTransitionCompleted = onModeTransitionCompleted
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    deinit {
      MainActor.assumeIsolated {
        removeWindowObservers()
        removeExpandedMinimumConstraints()
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil {
        frameAnimation?.invalidate()
        frameAnimation = nil
        isAnimatingModeTransition = false
        isAnimatingPaneGrowth = false
        removeExpandedMinimumConstraints()
      }
      fullScreenState?.window = window
      installWindowObservers()
      scheduleModeUpdate()
    }

    private func installWindowObservers() {
      removeWindowObservers()
      guard let window else { return }

      let center = NotificationCenter.default
      for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
        windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) {
          [weak self] _ in
          MainActor.assumeIsolated {
            guard let self, let state = self.fullScreenState else { return }
            if name == NSWindow.didEnterFullScreenNotification {
              state.isFullScreen = true
            } else if state.didExit() {
              DispatchQueue.main.async { [weak self] in self?.onCompactAfterExit() }
            }
          }
        })
      }
      for name in [
        NSWindow.willStartLiveResizeNotification,
        NSWindow.didResizeNotification,
      ] {
        windowObservers.append(
          center.addObserver(
            forName: name,
            object: window,
            queue: .main
          ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
              guard let self, let window else { return }
              if name == NSWindow.willStartLiveResizeNotification { self.onLiveResizeChange(true) }
              self.enforceWindowConstraints(on: window)
            }
          }
        )
      }
      windowObservers.append(
        center.addObserver(
          forName: NSWindow.didEndLiveResizeNotification,
          object: window,
          queue: .main
        ) { [weak self, weak window] _ in
          MainActor.assumeIsolated {
            guard let self, let window else { return }
            self.enforceWindowConstraints(on: window)
            self.persistCompactContentWidth(from: window)
            self.onLiveResizeChange(false)
          }
        }
      )
    }

    private func removeWindowObservers() {
      let center = NotificationCenter.default
      windowObservers.forEach(center.removeObserver)
      windowObservers.removeAll()
    }

    /// SwiftUI windows use Auto Layout, so AppKit explicitly ignores
    /// NSWindow's minSize/contentMinSize while live-resize tracking. Put
    /// the expanded floor on the hosting content view, where AppKit's
    /// resize machinery can reject an undersized frame before rendering.
    private func applyExpandedMinimumConstraints(
      _ minimumSize: NSSize,
      to window: NSWindow
    ) {
      guard let contentView = window.contentView else { return }

      if constrainedContentView !== contentView {
        removeExpandedMinimumConstraints()

        let widthConstraint = contentView.widthAnchor.constraint(
          greaterThanOrEqualToConstant: minimumSize.width
        )
        widthConstraint.identifier = "Keira.Library.ExpandedMinimumWidth"
        let heightConstraint = contentView.heightAnchor.constraint(
          greaterThanOrEqualToConstant: minimumSize.height
        )
        heightConstraint.identifier = "Keira.Library.ExpandedMinimumHeight"

        constrainedContentView = contentView
        expandedMinimumWidthConstraint = widthConstraint
        expandedMinimumHeightConstraint = heightConstraint
        NSLayoutConstraint.activate([widthConstraint, heightConstraint])
      }

      expandedMinimumWidthConstraint?.constant = minimumSize.width
      expandedMinimumHeightConstraint?.constant = minimumSize.height
    }

    private func removeExpandedMinimumConstraints() {
      let constraints = [
        expandedMinimumWidthConstraint,
        expandedMinimumHeightConstraint,
      ].compactMap { $0 }
      NSLayoutConstraint.deactivate(constraints)
      expandedMinimumWidthConstraint = nil
      expandedMinimumHeightConstraint = nil
      constrainedContentView = nil
    }

    func setMode(
      isCompact: Bool,
      isSidebarPresented: Bool = true,
      isInspectorPresented: Bool = true,
      minimumContentWidth: CGFloat,
      minimumContentHeight: CGFloat,
      maximumContentWidth: CGFloat?,
      compactContentWidth: CGFloat,
      expandedContentWidth: CGFloat
    ) {
      guard
        self.isCompact != isCompact
          || self.isSidebarPresented != isSidebarPresented
          || self.isInspectorPresented != isInspectorPresented
          || self.minimumContentWidth != minimumContentWidth
          || self.minimumContentHeight != minimumContentHeight
          || self.maximumContentWidth != maximumContentWidth
          || self.compactContentWidth != compactContentWidth
          || self.expandedContentWidth != expandedContentWidth
          || appliedMode == nil
      else { return }

      let remainsExpanded =
        appliedMode == false
        && !self.isCompact
        && !isCompact
      if remainsExpanded {
        let revealsSidebar = !self.isSidebarPresented && isSidebarPresented
        let revealsInspector = !self.isInspectorPresented && isInspectorPresented
        if revealsSidebar != revealsInspector {
          pendingPaneGrowthEdge = revealsSidebar ? .leading : .trailing
        } else if self.isSidebarPresented != isSidebarPresented
          || self.isInspectorPresented != isInspectorPresented
        {
          pendingPaneGrowthEdge = nil
        }
      } else if self.isCompact != isCompact {
        pendingPaneGrowthEdge = nil
      }

      self.isCompact = isCompact
      self.isSidebarPresented = isSidebarPresented
      self.isInspectorPresented = isInspectorPresented
      self.minimumContentWidth = minimumContentWidth
      self.minimumContentHeight = minimumContentHeight
      self.maximumContentWidth = maximumContentWidth
      self.compactContentWidth = compactContentWidth
      self.expandedContentWidth = expandedContentWidth
      scheduleModeUpdate()
    }

    private func scheduleModeUpdate() {
      updateGeneration = UUID()
      let generation = updateGeneration
      DispatchQueue.main.async { [weak self] in
        guard let self, self.updateGeneration == generation else { return }
        self.applyModeIfNeeded()
      }
    }

    private func applyModeIfNeeded() {
      guard let window else { return }
      // The SwiftUI scene owns the theme-frame and toolbar configuration.
      // Mutating styleMask, toolbar, or titlebar state from this
      // representable can recursively enter AppKit layout.
      // This bridge stays intentionally limited to sizing and a semantic
      // accessibility label, neither of which competes with SwiftUI's
      // window-style lifecycle.
      if !didSetAccessibilityLabel {
        window.setAccessibilityLabel("Keira Library")
        didSetAccessibilityLabel = true
      }

      let minimumSize = NSSize(
        width: max(minimumContentWidth, 1),
        height: max(minimumContentHeight, 1)
      )
      let maximumSize = NSSize(
        width: max(maximumContentWidth ?? CGFloat.greatestFiniteMagnitude, minimumSize.width),
        height: CGFloat.greatestFiniteMagnitude
      )
      // Attaching the reporter to an already-full library is not a mode
      // transition. Preserve AppKit's restored user frame and only
      // enforce the section-aware minimum. Compact mode still performs
      // its initial shrink and records that full frame for restoration.
      if appliedMode == nil, !isCompact {
        appliedMode = false
        enforcesCompactMaximum = false
        window.contentMaxSize = Self.unconstrainedMaximumContentSize
        applyMinimumContentSize(
          minimumSize,
          to: window,
          animated: false
        )
        return
      }

      if appliedMode == nil, isCompact {
        appliedMode = true
        enforcesCompactMaximum = false
        window.contentMinSize = minimumSize

        let compactWidth = max(compactContentWidth, minimumSize.width)
        let currentContentSize = window.contentRect(forFrameRect: window.frame).size
        if currentContentSize.width > compactWidth + 1 {
          // AppKit restored a full-size frame even though the compact
          // preference is active. Preserve that real frame.
          expandedFrame = window.frame
        } else {
          // AppKit restored the already-compact frame. Reconstruct
          // the last expanded frame from the width persisted by the
          // SwiftUI shell so the first expand click has somewhere
          // meaningful to return to.
          expandedFrame = frame(
            for: window,
            contentSize: NSSize(
              width: max(expandedContentWidth, compactWidth),
              height: max(currentContentSize.height, minimumSize.height)
            )
          )
        }
        resize(
          window,
          toContentSize: NSSize(
            width: min(compactWidth, maximumSize.width),
            height: max(currentContentSize.height, minimumSize.height)
          ),
          animated: false
        )
        applyContentSizeConstraints(
          minimumSize: minimumSize,
          maximumSize: maximumSize,
          to: window,
          animated: false
        )
        enforcesCompactMaximum = true
        enforceCompactConstraints(on: window)
        return
      }

      guard appliedMode != isCompact else {
        guard !isAnimatingModeTransition, !isAnimatingPaneGrowth else { return }
        // A panel-handle drag can raise the section-aware minimum on
        // every pointer event. Starting a new AppKit frame animation
        // for each event is the narrow-window jitter we want to avoid;
        // direct manipulation should track the pointer synchronously.
        if isCompact {
          enforcesCompactMaximum = true
          applyContentSizeConstraints(
            minimumSize: minimumSize,
            maximumSize: maximumSize,
            to: window,
            animated: NSEvent.pressedMouseButtons == 0
          )
        } else {
          enforcesCompactMaximum = false
          window.contentMaxSize = Self.unconstrainedMaximumContentSize
          let growthEdge = pendingPaneGrowthEdge
          pendingPaneGrowthEdge = nil
          applyMinimumContentSize(
            minimumSize,
            to: window,
            animated: growthEdge != nil || NSEvent.pressedMouseButtons == 0,
            growthEdge: growthEdge
          )
        }
        return
      }

      if isCompact {
        // Lower the constraint before shrinking so AppKit does not
        // fight the right-anchored frame animation.
        enforcesCompactMaximum = false
        removeExpandedMinimumConstraints()
        window.contentMaxSize = Self.unconstrainedMaximumContentSize
        window.contentMinSize = minimumSize
        expandedFrame = window.frame
        let contentRect = window.contentRect(forFrameRect: window.frame)
        let targetContentSize = NSSize(
          width: min(
            max(compactContentWidth, minimumSize.width),
            maximumSize.width
          ),
          height: max(contentRect.height, minimumSize.height)
        )
        isAnimatingModeTransition = true
        resize(
          window,
          toContentSize: targetContentSize,
          animated: true
        ) { [weak self] in
          guard let self, self.isCompact, let window = self.window else { return }
          self.applyContentSizeConstraints(
            minimumSize: minimumSize,
            maximumSize: maximumSize,
            to: window,
            animated: false
          )
          self.enforcesCompactMaximum = true
          self.enforceCompactConstraints(on: window)
          self.isAnimatingModeTransition = false
          self.onModeTransitionCompleted(true)
        }
      } else {
        enforcesCompactMaximum = false
        window.contentMaxSize = Self.unconstrainedMaximumContentSize
        isAnimatingModeTransition = true
        if let expandedFrame {
          let savedContentSize = window.contentRect(forFrameRect: expandedFrame).size
          resize(
            window,
            toContentSize: NSSize(
              width: max(savedContentSize.width, minimumSize.width),
              height: max(savedContentSize.height, minimumSize.height)
            ),
            animated: true
          ) { [weak self] in
            guard let self, !self.isCompact, let window = self.window else { return }
            self.applyMinimumContentSize(
              minimumSize,
              to: window,
              animated: false
            )
            self.isAnimatingModeTransition = false
            self.onModeTransitionCompleted(false)
          }
        } else {
          resize(
            window,
            toContentSize: NSSize(
              width: max(Self.expandedDefaultContentSize.width, minimumSize.width),
              height: max(Self.expandedDefaultContentSize.height, minimumSize.height)
            ),
            animated: true
          ) { [weak self] in
            guard let self, !self.isCompact, let window = self.window else { return }
            self.applyMinimumContentSize(
              minimumSize,
              to: window,
              animated: false
            )
            self.isAnimatingModeTransition = false
            self.onModeTransitionCompleted(false)
          }
        }
      }

      appliedMode = isCompact
    }

    /// SwiftUI can republish an unconstrained scene size during a live
    /// resize. Reassert the active mode's bounds at the start of every
    /// drag and after every resize so the window cannot temporarily pass
    /// its floor and compress its panes before snapping back on mouse-up.
    private func enforceWindowConstraints(on window: NSWindow) {
      guard !isAnimatingModeTransition, !isAnimatingPaneGrowth else { return }
      if isCompact {
        enforceCompactConstraints(on: window)
      } else {
        enforceExpandedConstraints(on: window)
      }
    }

    private func enforceExpandedConstraints(on window: NSWindow) {
      guard !isEnforcingWindowConstraints else { return }

      let minimumSize = NSSize(
        width: max(minimumContentWidth, 1),
        height: max(minimumContentHeight, 1)
      )
      let currentSize = window.contentRect(forFrameRect: window.frame).size
      let targetSize = NSSize(
        width: max(currentSize.width, minimumSize.width),
        height: max(currentSize.height, minimumSize.height)
      )

      isEnforcingWindowConstraints = true
      defer { isEnforcingWindowConstraints = false }

      applyExpandedMinimumConstraints(minimumSize, to: window)
      if targetSize != currentSize {
        resize(window, toContentSize: targetSize, animated: false)
      }
      if window.contentMinSize != minimumSize { window.contentMinSize = minimumSize }
      if window.contentMaxSize != Self.unconstrainedMaximumContentSize {
        window.contentMaxSize = Self.unconstrainedMaximumContentSize
      }
    }

    /// Reassert the compact bounds during live resize so a second drag
    /// cannot escape the width cap.
    /// The height floor is resolved from the actual compact width here,
    /// keeping the complete square preview visible at every width without
    /// waiting for a subsequent SwiftUI layout pass.
    private func enforceCompactConstraints(on window: NSWindow) {
      guard isCompact,
        enforcesCompactMaximum,
        !isEnforcingWindowConstraints,
        let maximumContentWidth
      else { return }

      let currentSize = window.contentRect(forFrameRect: window.frame).size
      let targetWidth = min(
        max(currentSize.width, minimumContentWidth),
        max(maximumContentWidth, minimumContentWidth)
      )
      let dynamicMinimumHeight = LibraryShellMetrics.minimumModernCompactWindowHeight(
        for: targetWidth
      )
      let minimumSize = NSSize(
        width: max(minimumContentWidth, 1),
        height: max(dynamicMinimumHeight, 1)
      )
      let maximumSize = NSSize(
        width: max(maximumContentWidth, minimumSize.width),
        height: CGFloat.greatestFiniteMagnitude
      )
      let targetSize = NSSize(
        width: targetWidth,
        height: max(currentSize.height, minimumSize.height)
      )

      isEnforcingWindowConstraints = true
      defer { isEnforcingWindowConstraints = false }

      // Lowering the minimum before shrinking is safe and lets the
      // window follow a narrower preview. When the minimum rises, grow
      // from the explicit right-anchored frame before publishing it.
      if minimumSize.height <= window.contentMinSize.height {
        window.contentMinSize = minimumSize
      }
      if targetSize != currentSize {
        resize(window, toContentSize: targetSize, animated: false)
      }
      window.contentMinSize = minimumSize
      window.contentMaxSize = maximumSize
    }

    /// Persist the chosen compact width after AppKit finishes the live
    /// resize. Avoiding SceneStorage writes on every pointer event keeps
    /// the resize path native and immediate.
    private func persistCompactContentWidth(from window: NSWindow) {
      guard isCompact else { return }
      let liveWidth = window.contentRect(forFrameRect: window.frame).width
      let width = LibraryShellMetrics.resolvedModernInspectorWidth(
        storedWidth: Double(liveWidth),
        measuredWidth: nil,
        frozenWidth: nil
      )
      guard abs(width - compactContentWidth) > 0.5 else { return }
      compactContentWidth = width
      onCompactContentWidthChange(width)
    }

    private func applyContentSizeConstraints(
      minimumSize: NSSize,
      maximumSize: NSSize,
      to window: NSWindow,
      animated: Bool
    ) {
      removeExpandedMinimumConstraints()
      let currentSize = window.contentRect(forFrameRect: window.frame).size
      let targetSize = NSSize(
        width: min(max(currentSize.width, minimumSize.width), maximumSize.width),
        height: max(currentSize.height, minimumSize.height)
      )

      if targetSize != currentSize {
        resize(window, toContentSize: targetSize, animated: animated)
      }
      window.contentMinSize = minimumSize
      window.contentMaxSize = maximumSize
    }

    private func applyMinimumContentSize(
      _ minimumSize: NSSize,
      to window: NSWindow,
      animated: Bool,
      growthEdge: LibraryShellMetrics.PanelEdge? = nil
    ) {
      let currentSize = window.contentRect(forFrameRect: window.frame).size
      if let growthEdge,
        animated,
        currentSize.width < minimumSize.width
      {
        isAnimatingPaneGrowth = true
        resize(
          window,
          toContentSize: NSSize(
            width: minimumSize.width,
            height: max(currentSize.height, minimumSize.height)
          ),
          animated: true,
          growthEdge: growthEdge,
          duration: LibraryShellMetrics.paneVisibilityTransitionDuration
        ) { [weak self] in
          guard let self, let window = self.window else { return }
          self.isAnimatingPaneGrowth = false
          if !self.isCompact {
            let latestMinimumSize = NSSize(
              width: max(self.minimumContentWidth, 1),
              height: max(self.minimumContentHeight, 1)
            )
            self.applyExpandedMinimumConstraints(latestMinimumSize, to: window)
            window.contentMinSize = latestMinimumSize
            window.contentMaxSize = Self.unconstrainedMaximumContentSize
          }
          self.scheduleModeUpdate()
        }
        return
      }

      // Grow from the current frame before raising AppKit's constraint.
      // Setting contentMinSize first lets NSWindow choose its own anchor,
      // which can make a newly reopened leading sidebar grow rightward.
      ensureMinimumContentSize(
        window,
        minimumSize: minimumSize,
        animated: animated
      )
      applyExpandedMinimumConstraints(minimumSize, to: window)
      window.contentMinSize = minimumSize
    }

    private func ensureMinimumContentSize(
      _ window: NSWindow,
      minimumSize: NSSize,
      animated: Bool
    ) {
      let currentSize = window.contentRect(forFrameRect: window.frame).size
      guard currentSize.width < minimumSize.width || currentSize.height < minimumSize.height else {
        return
      }
      resize(
        window,
        toContentSize: NSSize(
          width: max(currentSize.width, minimumSize.width),
          height: max(currentSize.height, minimumSize.height)
        ),
        animated: animated
      )
    }

    private func resize(
      _ window: NSWindow,
      toContentSize contentSize: NSSize,
      animated: Bool,
      growthEdge: LibraryShellMetrics.PanelEdge? = nil,
      duration: TimeInterval = LibraryShellMetrics.windowModeTransitionDuration,
      completion: (@MainActor @Sendable () -> Void)? = nil
    ) {
      let targetFrame = frame(
        for: window,
        contentSize: contentSize,
        growthEdge: growthEdge
      )

      frameAnimation?.invalidate()
      frameAnimation = nil
      guard animated, window.isVisible, !window.isMiniaturized,
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
        window.setFrame(targetFrame, display: true)
        completion?()
        return
      }

      // Start on the first display tick after the titlebar and minimum
      // constraints have settled. Interpolating the edges independently
      // keeps the stationary edge pixel-aligned, even at fractional progress.
      let initial = window.frame
      guard initial != targetFrame else {
        completion?()
        return
      }
      let animation = KeiraNativeSplitView.SidebarDisplayLinkAnimation(
        view: self, duration: duration, startPosition: 0, endPosition: 1
      ) { [weak window] progress in
        let frame = Self.interpolatedFrame(from: initial, to: targetFrame, progress: progress)
        window?.setFrame(frame, display: true)
      } completion: { [weak self, weak window] in
        self?.frameAnimation = nil
        window?.setFrame(targetFrame, display: true)
        completion?()
      }
      frameAnimation = animation
      animation.start()
    }

    static func interpolatedFrame(from start: CGRect, to end: CGRect, progress: CGFloat) -> CGRect {
      func edge(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + ((b - a) * progress).rounded() }
      let x = edge(start.minX, end.minX)
      let y = edge(start.minY, end.minY)
      return CGRect(x: x, y: y, width: edge(start.maxX, end.maxX) - x,
                    height: edge(start.maxY, end.maxY) - y)
    }

    private func frame(
      for window: NSWindow,
      contentSize: NSSize,
      growthEdge: LibraryShellMetrics.PanelEdge? = nil
    ) -> NSRect {
      let currentFrame = window.frame
      var targetFrame = window.frameRect(
        forContentRect: NSRect(origin: .zero, size: contentSize)
      )

      // Preserve the current upper-right anchor when possible, but keep
      // the titlebar and traffic lights reachable after display changes
      // or when restored panel widths exceed a small screen.
      if let visibleFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
        if let growthEdge {
          targetFrame = LibraryShellMetrics.paneGrowthFrame(
            currentFrame: currentFrame,
            targetSize: targetFrame.size,
            visibleFrame: visibleFrame,
            growthEdge: growthEdge
          )
        } else {
          targetFrame = LibraryShellMetrics.rightAnchoredFrame(
            currentFrame: currentFrame,
            targetSize: targetFrame.size,
            visibleFrame: visibleFrame
          )
        }
      } else {
        targetFrame.origin.x =
          growthEdge == .trailing
          ? currentFrame.minX
          : currentFrame.maxX - targetFrame.width
        targetFrame.origin.y = currentFrame.maxY - targetFrame.height
      }

      return targetFrame
    }
  }
}
