import AppKit
import SwiftUI

/// Replaces AppKit's automatic unified-toolbar inset while keeping the clip
/// view at the window edge.
struct KEIRAScrollContentInsetInstaller: NSViewRepresentable {
  let topInset: CGFloat

  func makeNSView(context: Context) -> InstallingView {
    InstallingView(topInset: topInset)
  }

  func updateNSView(_ nsView: InstallingView, context: Context) {
    nsView.setTopInset(topInset)
  }

  static func dismantleNSView(_ nsView: InstallingView, coordinator: Void) {
    nsView.tearDown()
  }

  final class InstallingView: NSView {
    private var topInset: CGFloat
    private weak var scrollView: NSScrollView?
    private var originalAutomaticallyAdjustsContentInsets = true
    private var originalContentInsets = NSEdgeInsetsZero
    private var installationGeneration = UUID()
    private var windowObservers: [NSObjectProtocol] = []

    init(topInset: CGFloat) {
      self.topInset = topInset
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
        installImmediatelyOrSchedule()
      } else {
        restoreScrollView()
      }
    }

    override func viewDidMoveToSuperview() {
      super.viewDidMoveToSuperview()
      installImmediatelyOrSchedule()
    }

    override func layout() {
      super.layout()
      // AppKit may replace the inspector scroll view or republish automatic
      // safe-area insets during the same layout pass as a window resize. Make
      // the precise inset part of that pass so no incorrect frame is drawn.
      installImmediatelyOrSchedule()
    }

    func setTopInset(_ topInset: CGFloat) {
      self.topInset = topInset
      // Reassert the actual AppKit properties even when the requested value is
      // unchanged. A resize can reset them without causing a SwiftUI value
      // change, which was the source of the growing gap above the preview.
      installImmediatelyOrSchedule()
    }

    func tearDown() {
      removeWindowObservers()
      restoreScrollView()
    }

    func restoreScrollView() {
      installationGeneration = UUID()
      detachCurrentScrollView()
    }

    private func detachCurrentScrollView() {
      let installedScrollView = scrollView
      scrollView = nil
      installedScrollView?.automaticallyAdjustsContentInsets =
        originalAutomaticallyAdjustsContentInsets
      installedScrollView?.contentInsets = originalContentInsets
    }

    private func installWindowObservers(on window: NSWindow) {
      let center = NotificationCenter.default
      for name in [
        NSWindow.willStartLiveResizeNotification,
        NSWindow.didResizeNotification,
        NSWindow.didEndLiveResizeNotification,
      ] {
        windowObservers.append(
          center.addObserver(
            forName: name,
            object: window,
            queue: .main
          ) { [weak self] _ in
            MainActor.assumeIsolated {
              self?.installImmediatelyOrSchedule()
            }
          }
        )
      }
    }

    private func removeWindowObservers() {
      let center = NotificationCenter.default
      windowObservers.forEach(center.removeObserver)
      windowObservers.removeAll()
    }

    private func installImmediatelyOrSchedule() {
      if installIfAvailable() {
        return
      }
      scheduleInstallation()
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
      guard installIfAvailable() else {
        guard remainingAttempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
          self?.installIfAvailable(
            generation: generation,
            remainingAttempts: remainingAttempts - 1
          )
        }
        return
      }
    }

    @discardableResult
    private func installIfAvailable() -> Bool {
      guard let enclosingScrollView = self.enclosingScrollView else {
        return false
      }
      if scrollView !== enclosingScrollView {
        detachCurrentScrollView()
        scrollView = enclosingScrollView
        originalAutomaticallyAdjustsContentInsets =
          enclosingScrollView.automaticallyAdjustsContentInsets
        originalContentInsets = enclosingScrollView.contentInsets
      }
      applyInset()
      return true
    }

    private func applyInset() {
      guard let scrollView else { return }
      var insets = originalContentInsets
      insets.top = topInset
      if scrollView.automaticallyAdjustsContentInsets {
        scrollView.automaticallyAdjustsContentInsets = false
      }
      let currentInsets = scrollView.contentInsets
      if currentInsets.top != insets.top
        || currentInsets.left != insets.left
        || currentInsets.bottom != insets.bottom
        || currentInsets.right != insets.right
      {
        scrollView.contentInsets = insets
      }
    }
  }
}
