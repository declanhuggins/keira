import AppKit
import QuartzCore
import SwiftUI

/// Refines native split-divider artwork without replacing the split view's
/// resizing behavior.
struct KEIRAInspectorDividerOffsetInstaller: NSViewRepresentable {
  let topInset: CGFloat
  let blockedResizeWidth: CGFloat
  var hidesDivider = false

  func makeNSView(context: Context) -> InstallingView {
    InstallingView(
      topInset: topInset,
      blockedResizeWidth: blockedResizeWidth,
      hidesDivider: hidesDivider
    )
  }

  func updateNSView(_ nsView: InstallingView, context: Context) {
    nsView.update(
      topInset: topInset,
      blockedResizeWidth: blockedResizeWidth,
      hidesDivider: hidesDivider
    )
  }

  static func dismantleNSView(_ nsView: InstallingView, coordinator: Void) {
    nsView.restoreDivider()
  }

  final class InstallingView: NSView {
    private var topInset: CGFloat
    private var blockedResizeWidth: CGFloat
    private var hidesDivider: Bool
    private weak var splitView: NSSplitView?
    private weak var hitShieldHostView: NSView?
    private weak var dividerView: NSView?
    private weak var dividerLayer: CALayer?
    private var originalMask: CALayer?
    private var maskLayer: CAShapeLayer?
    private var dividerCursorTrackingArea: NSTrackingArea?
    private var hitShield: DividerToolbarHitShieldView?
    private var observationTokens: [NSObjectProtocol] = []
    private var installationGeneration = UUID()

    init(topInset: CGFloat, blockedResizeWidth: CGFloat, hidesDivider: Bool) {
      self.topInset = topInset
      self.blockedResizeWidth = blockedResizeWidth
      self.hidesDivider = hidesDivider
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      scheduleInstallation()
    }

    func update(topInset: CGFloat, blockedResizeWidth: CGFloat, hidesDivider: Bool) {
      let valuesChanged = self.topInset != topInset
        || self.blockedResizeWidth != blockedResizeWidth
        || self.hidesDivider != hidesDivider
      self.topInset = topInset
      self.blockedResizeWidth = blockedResizeWidth
      self.hidesDivider = hidesDivider
      if valuesChanged {
        updateMask()
      }
      if dividerView == nil {
        scheduleInstallation()
      }
    }

    func restoreDivider() {
      installationGeneration = UUID()
      stopObservingDivider()
      if dividerLayer?.mask === maskLayer {
        dividerLayer?.mask = originalMask
      }
      if let dividerCursorTrackingArea {
        dividerView?.removeTrackingArea(dividerCursorTrackingArea)
      }
      hitShield?.removeFromSuperview()
      splitView = nil
      hitShieldHostView = nil
      dividerView = nil
      dividerLayer = nil
      originalMask = nil
      maskLayer = nil
      dividerCursorTrackingArea = nil
      hitShield = nil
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
      guard let splitView = nearestSplitView(), let divider = divider(in: splitView) else {
        guard remainingAttempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
          self?.installIfAvailable(
            generation: generation,
            remainingAttempts: remainingAttempts - 1
          )
        }
        return
      }

      if dividerView !== divider {
        restoreDivider()
        guard let hitShieldHostView = splitView.superview else { return }
        self.splitView = splitView
        self.hitShieldHostView = hitShieldHostView
        dividerView = divider
        divider.wantsLayer = true
        guard let layer = divider.layer else { return }
        dividerLayer = layer
        originalMask = layer.mask
        let mask = CAShapeLayer()
        mask.fillColor = NSColor.black.cgColor
        maskLayer = mask
        layer.mask = mask
        let shield = DividerToolbarHitShieldView()
        hitShield = shield
        hitShieldHostView.addSubview(shield, positioned: .above, relativeTo: splitView)
        observe(
          divider: divider,
          splitView: splitView,
          hitShieldHostView: hitShieldHostView
        )
      }
      updateMask()
    }

    private func nearestSplitView() -> NSSplitView? {
      var ancestor = superview
      while let view = ancestor {
        if let splitView = view as? NSSplitView {
          return splitView
        }
        ancestor = view.superview
      }
      return nil
    }

    private func divider(in splitView: NSSplitView) -> NSView? {
      let arrangedViews = Set(splitView.arrangedSubviews.map(ObjectIdentifier.init))
      return splitView.subviews.first { view in
        !arrangedViews.contains(ObjectIdentifier(view))
          && view.bounds.width <= 8
          && view.bounds.height >= splitView.bounds.height * 0.5
      }
    }

    private func observe(
      divider: NSView,
      splitView: NSSplitView,
      hitShieldHostView: NSView
    ) {
      divider.postsFrameChangedNotifications = true
      divider.postsBoundsChangedNotifications = true
      splitView.postsFrameChangedNotifications = true
      splitView.postsBoundsChangedNotifications = true
      hitShieldHostView.postsFrameChangedNotifications = true
      hitShieldHostView.postsBoundsChangedNotifications = true
      let center = NotificationCenter.default
      for view in [divider, splitView, hitShieldHostView] {
        for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
          observationTokens.append(
            center.addObserver(
              forName: name,
              object: view,
              queue: .main
            ) { [weak self] _ in
              Task { @MainActor [weak self] in
                self?.updateMask()
              }
            }
          )
        }
      }
    }

    private func stopObservingDivider() {
      let center = NotificationCenter.default
      observationTokens.forEach(center.removeObserver)
      observationTokens.removeAll()
    }

    private func updateMask() {
      guard let dividerView, let maskLayer else { return }
      let bounds = dividerView.bounds
      let visibleHeight = max(0, bounds.height - topInset)
      let visibleRect = CGRect(
        x: bounds.minX,
        y: dividerView.isFlipped ? bounds.minY + topInset : bounds.minY,
        width: bounds.width,
        height: visibleHeight
      )
      maskLayer.frame = bounds
      maskLayer.path = hidesDivider
        ? nil
        : CGPath(rect: visibleRect, transform: nil)
      updateDividerCursorTrackingArea(in: hidesDivider ? bounds : visibleRect)

      guard let splitView, let hitShieldHostView, let hitShield else { return }
      let dividerFrame = hitShieldHostView.convert(dividerView.bounds, from: dividerView)
      let splitFrame = hitShieldHostView.convert(splitView.bounds, from: splitView)
      let shieldWidth = max(dividerFrame.width, blockedResizeWidth)
      let shieldHeight = min(topInset, splitFrame.height)
      let shieldOriginY = hitShieldHostView.isFlipped
        ? splitFrame.minY
        : splitFrame.maxY - shieldHeight
      hitShield.frame = CGRect(
        x: dividerFrame.midX - (shieldWidth / 2),
        y: shieldOriginY,
        width: shieldWidth,
        height: shieldHeight
      )
    }

    private func updateDividerCursorTrackingArea(in rect: CGRect) {
      guard let dividerView else { return }
      if let dividerCursorTrackingArea {
        dividerView.removeTrackingArea(dividerCursorTrackingArea)
      }
      let trackingArea = NSTrackingArea(
        rect: rect,
        options: [
          .mouseEnteredAndExited,
          .cursorUpdate,
          .activeInActiveApp,
        ],
        owner: self,
        userInfo: nil
      )
      dividerView.addTrackingArea(trackingArea)
      dividerCursorTrackingArea = trackingArea
    }

    override func cursorUpdate(with event: NSEvent) {
      NSCursor.resizeLeftRight.set()
    }

    override func mouseEntered(with event: NSEvent) {
      NSCursor.resizeLeftRight.set()
    }

    override func mouseExited(with event: NSEvent) {
      NSCursor.arrow.set()
    }
  }
}

private final class DividerToolbarHitShieldView: NSView {
  override var mouseDownCanMoveWindow: Bool { true }

  override func mouseDown(with event: NSEvent) {
    window?.performDrag(with: event)
  }
}
