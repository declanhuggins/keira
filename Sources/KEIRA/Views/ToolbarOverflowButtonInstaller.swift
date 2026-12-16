import AppKit
import SwiftUI

/// Gives AppKit's synthesized toolbar-overflow affordance the same Liquid
/// Glass treatment as Keira's explicit toolbar controls. AppKit owns the menu
/// and its contents; this bridge only replaces the visible trigger.
struct KEIRAToolbarOverflowButtonInstaller: NSViewRepresentable {
  let refreshToken: Bool
  let isEnabled: Bool

  func makeNSView(context: Context) -> InstallingView {
    InstallingView(refreshToken: refreshToken, isEnabled: isEnabled)
  }

  func updateNSView(_ nsView: InstallingView, context: Context) {
    nsView.refreshToken = refreshToken
    nsView.setEnabled(isEnabled)
  }

  static func dismantleNSView(_ nsView: InstallingView, coordinator: Void) {
    nsView.tearDown()
  }

  final class InstallingView: NSView {
    var refreshToken: Bool
    private var isEnabled: Bool
    private weak var systemControl: NSView?
    private weak var systemControlSuperview: NSView?
    private var originalAlphaValue: CGFloat?
    private var hostedButton: NSHostingView<AnyView>?
    private var resizeObserver: NSObjectProtocol?
    private var installationGeneration = UUID()

    init(refreshToken: Bool, isEnabled: Bool) {
      self.refreshToken = refreshToken
      self.isEnabled = isEnabled
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stopObservingWindow()
      if let window {
        resizeObserver = NotificationCenter.default.addObserver(
          forName: NSWindow.didResizeNotification,
          object: window,
          queue: .main
        ) { [weak self] _ in
          Task { @MainActor [weak self] in
            self?.scheduleInstallation()
          }
        }
      }
      scheduleInstallation()
    }

    func setEnabled(_ isEnabled: Bool) {
      self.isEnabled = isEnabled
      if isEnabled {
        scheduleInstallation()
      } else {
        restoreSystemButton()
      }
    }

    func restoreSystemButton() {
      installationGeneration = UUID()
      hostedButton?.removeFromSuperview()
      if let systemControl, let originalAlphaValue {
        systemControl.alphaValue = originalAlphaValue
      }
      systemControl = nil
      systemControlSuperview = nil
      originalAlphaValue = nil
      hostedButton = nil
    }

    func tearDown() {
      stopObservingWindow()
      restoreSystemButton()
    }

    private func stopObservingWindow() {
      if let resizeObserver {
        NotificationCenter.default.removeObserver(resizeObserver)
      }
      resizeObserver = nil
    }

    private func scheduleInstallation(remainingAttempts: Int = 12) {
      guard isEnabled else {
        restoreSystemButton()
        return
      }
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
      guard isEnabled, installationGeneration == generation else { return }
      guard let rootView = windowFrameView(), let overflowControl = overflowControl(in: rootView),
        let superview = overflowControl.superview
      else {
        restoreInstalledAppearance()
        guard remainingAttempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
          self?.installIfAvailable(
            generation: generation,
            remainingAttempts: remainingAttempts - 1
          )
        }
        return
      }

      if systemControl !== overflowControl || systemControlSuperview !== superview {
        restoreInstalledAppearance()
        systemControl = overflowControl
        systemControlSuperview = superview
        originalAlphaValue = overflowControl.alphaValue
        overflowControl.alphaValue = 0
      }

      let host = hostedButton ?? makeHostedButton()
      hostedButton = host
      let hostSize = CGSize(width: 42, height: LibraryShellMetrics.unifiedToolbarHeight)
      host.frame = CGRect(
        x: overflowControl.frame.midX - (hostSize.width / 2),
        y: overflowControl.frame.midY - (hostSize.height / 2),
        width: hostSize.width,
        height: hostSize.height
      )
      if host.superview !== superview {
        host.removeFromSuperview()
        superview.addSubview(host, positioned: .above, relativeTo: overflowControl)
      }
    }

    private func restoreInstalledAppearance() {
      hostedButton?.removeFromSuperview()
      if let systemControl, let originalAlphaValue {
        systemControl.alphaValue = originalAlphaValue
      }
      systemControl = nil
      systemControlSuperview = nil
      originalAlphaValue = nil
    }

    private func windowFrameView() -> NSView? {
      var view = window?.contentView
      while let superview = view?.superview {
        view = superview
      }
      return view
    }

    private func overflowControl(in view: NSView) -> NSView? {
      guard view !== hostedButton else { return nil }
      if isOverflowControl(view) {
        return view
      }
      for subview in view.subviews {
        if let control = overflowControl(in: subview) {
          return control
        }
      }
      return nil
    }

    private func isOverflowControl(_ view: NSView) -> Bool {
      let identity = [
        view.accessibilityLabel() ?? "",
        view.toolTip ?? "",
        view.accessibilityIdentifier(),
      ]
      .joined(separator: " ")
      .lowercased()
      return identity.contains("more toolbar items")
        || (identity.contains("toolbar") && identity.contains("overflow"))
    }

    private func makeHostedButton() -> NSHostingView<AnyView> {
      NSHostingView(
        rootView: AnyView(
          Button { [weak self] in
            _ = self?.systemControl?.accessibilityPerformPress()
          } label: {
            Label("More Toolbar Items", systemImage: "chevron.right.2")
              .labelStyle(.iconOnly)
          }
          .keiraCircularToolbarButtonStyle(fallbackStyle: .automatic)
          .help("More toolbar items")
          .frame(width: 42, height: LibraryShellMetrics.unifiedToolbarHeight)
        )
      )
    }
  }
}
