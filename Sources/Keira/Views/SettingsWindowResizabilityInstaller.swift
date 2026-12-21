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
        window.styleMask.formUnion([.resizable, .miniaturizable])
        window.contentMinSize = minimumContentSize
        window.contentMaxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = true
        window.standardWindowButton(.zoomButton)?.isEnabled = true
    }

    final class InstallingView: NSView {
        var minimumContentSize: NSSize
        private weak var observedWindow: NSWindow?
        private var windowObservationTokens: [NSObjectProtocol] = []

        init(minimumContentSize: NSSize) {
            self.minimumContentSize = minimumContentSize
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            stopObservingWindow()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeAttachedWindow()
            installResizeBehavior()
        }

        func installResizeBehavior() {
            guard let window else { return }

            Self.configure(window, minimumContentSize: minimumContentSize)
        }

        private func observeAttachedWindow() {
            guard observedWindow !== window else { return }
            stopObservingWindow()
            guard let window else { return }
            observedWindow = window

            let notifications: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didUpdateNotification,
            ]
            windowObservationTokens = notifications.map { name in
                NotificationCenter.default.addObserver(
                    forName: name,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    guard let self, let window, self.window === window else { return }
                    self.installResizeBehavior()
                }
            }
        }

        private func stopObservingWindow() {
            for token in windowObservationTokens {
                NotificationCenter.default.removeObserver(token)
            }
            windowObservationTokens.removeAll()
            observedWindow = nil
        }

        @MainActor
        private static func configure(_ window: NSWindow, minimumContentSize: NSSize) {
            SettingsWindowResizabilityInstaller.configure(
                window,
                minimumContentSize: minimumContentSize
            )
        }
    }
}
