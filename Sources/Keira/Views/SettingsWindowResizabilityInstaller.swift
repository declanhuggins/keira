import AppKit
import SwiftUI

/// `Settings` scenes remain content-locked on current macOS releases even
/// when SwiftUI accepts `.windowResizability(.contentMinSize)`. This zero-size
/// bridge restores the native resizing and minimizing controls without owning or
/// retaining the scene's window.
struct SettingsWindowResizabilityInstaller: NSViewRepresentable {
    let minimumContentSize: NSSize

    func makeNSView(context: Context) -> InstallingView {
        InstallingView(minimumContentSize: minimumContentSize)
    }

    func updateNSView(_ nsView: InstallingView, context: Context) {
        nsView.minimumContentSize = minimumContentSize
        nsView.installResizeBehavior()
    }

    @MainActor
    static func configure(_ window: NSWindow, minimumContentSize: NSSize) {
        // Scrolling also posts didUpdate. Assigning even an unchanged style
        // can make AppKit rebuild the titlebar and revalidate its buttons.
        let required: NSWindow.StyleMask = [.resizable, .miniaturizable]
        if !window.styleMask.contains(required) { window.styleMask.formUnion(required) }
        if window.contentMinSize != minimumContentSize { window.contentMinSize = minimumContentSize }
        let maximum = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if window.contentMaxSize != maximum { window.contentMaxSize = maximum }
        for kind in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] {
            if let button = window.standardWindowButton(kind), !button.isEnabled {
                button.isEnabled = true
            }
        }
    }

    final class InstallingView: NSView {
        var minimumContentSize: NSSize

        init(minimumContentSize: NSSize) {
            self.minimumContentSize = minimumContentSize
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // AppKit posts these synchronously on the main thread. Selector
            // observers do not retain the view or need cleanup in deinit.
            let center = NotificationCenter.default
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
                center.removeObserver(self, name: name, object: nil)
                if let window {
                    center.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
                }
            }
            installResizeBehavior()
        }

        func installResizeBehavior() {
            guard let window else { return }

            SettingsWindowResizabilityInstaller.configure(window, minimumContentSize: minimumContentSize)
        }

        @objc private func windowChanged(_ notification: Notification) {
            guard let window, notification.object as? NSWindow === window else { return }
            installResizeBehavior()
        }
    }
}
